# 22: Pre-release engineering roadmap

**Decision:** Complete phases 50–61 while Serena is private. All twelve phases block the first
public release. Priority sets the order of work, not whether a phase is optional. The
[public launch runbook](23-going-public-and-self-hosted-binaries-plan.md) starts after
[release review](#release-review). [Swift hot reload](24-live-swift-hot-reloading-plan.md)
is post-launch work.

**Private verification: 8 of 12 phases complete.** Keep launch on hold. The four open phases
need [reader, IME and desktop sessions](22-desktop-verification.md), [endurance verification](22-endurance.md#runner-and-evidence-requirements)
and [benchmark coverage](#60-comparative-benchmarks). Linux arm64 passed the idle memory gate
with default CPU affinity after the image atlas fix. On 2026-12-14, the hosted
[Linux and Windows offscreen soaks](22-endurance.md#hosted-release-runs) passed at `ebb880b`
on `wgpuNative` CPU adapters; neither run verifies a physical GPU or a presented desktop.
A check mark requires reproducible evidence and independent review. An automated provider
probe isn't a screen reader test. Offscreen GPU completions aren't displayed frames.

## Scope and baseline

The audit compared Serena `58e110d` with [Rune `3b47d2867`](https://github.com/anomalyco/rune/tree/3b47d2867ec7d1c4d8f314da56cf63fac4e37896).
It traced desktop, rendering, and tooling call paths and reproduced the drag bug below in an
external Swift app. It did not measure comparative speed, physical GPU memory, or live screen
reader behavior. The [benchmark study](13-cross-framework-benchmark-plan.md) and
[gap analysis](17-comprehensive-gap-audit-vs-rune.md) describe their own pinned revisions.

Keep the [two-actor design](../ARCHITECTURE.md#trace-a-frame): the OS main thread owns windows,
`@AppActor` owns view evaluation and layout, and `@RenderActor` consumes noncopyable `SceneCommit`
values on a dedicated thread. Keep the umbrella small and make inspection an explicit dependency.
Rune's [retained-layer presenter](https://github.com/anomalyco/rune/blob/3b47d2867/crates/rune-present/src/bridge/executor.rs#L35)
is useful for comparison, but its optional sampling thread isn't a general render thread.

Do not expand into mobile, web hosts, a media stack, a JavaScript runtime, or a new rendering
backend for this release. Use real desktop applications to decide which controls to add.

## Execution checklist

| Done | Phase | Priority | Required result | Evidence |
| --- | --- | --- | --- | --- |
| [ ] | [50](#50-native-accessibility) | P0 | Reader actions reach the right window. | [Native provider checks](22-native-accessibility.md); VoiceOver, NVDA and Orca still required. |
| [x] | [51](#51-cached-subtree-correctness) | P0 | Cache hits behave like fresh evaluations. | `3b5012d` [gesture regression](../Tests/SerenaTestingTests/CachedSubtreeGestureTests.swift) and registration parity. |
| [x] | [52](#52-gpu-resource-ownership) | P0 | Both backends enforce byte budgets. | `bd5e95c` [inventories and retirement](22-gpu-residency.md) on Metal and WebGPU. |
| [x] | [53](#53-source-and-test-organization) | P0 | CI prevents structural exceptions from growing. | `1f2c97d` layout split, `e1b9430` file moves, `f46207e` [CI ceilings](../Tools/Structure). |
| [x] | [54](#54-host-boundaries-and-public-api) | P1 | UI builds without concrete drivers. | `3b5012d` [API inventory](22-public-api.md), fresh builds, and external consumer tests. |
| [ ] | [55](#55-text-shaping-and-input) | P1 | Layout and native input agree. | `ffe223e` [Unicode](22-bidi.md) and [static shaping](22-harfbuzz.md); [live IME](22-desktop-verification.md#55-verify-candidate-placement-commit-and-cancellation) still required. |
| [x] | [56](#56-incremental-layout-and-gpu-uploads) | P1 | Eligible edits avoid root solves and full uploads. | `ca41468` [same edit, both counters and pixel parity](22-uploads.md#one-edit-through-both-stages) on Metal and WebGPU. |
| [x] | [57](#57-production-integration) | P1 | Each finding has a real caller or an explicit limit. | `b30d684` highlighting, `d515e56` smoothing, [picking contract](../Sources/Serena/Serena.docc/AgentInspectionAndMCP.md). |
| [x] | [58](#58-inspection-and-replay) | P1 | Diagnose setups, reject stale actions, and replay failures. | `3b5012d`, `adeafd1` [inspector and capture guide](../Sources/Serena/Serena.docc/AgentInspectionAndMCP.md). |
| [ ] | [59](#59-desktop-integration-and-endurance) | P1 | Packaged apps pass native and recovery checks. | [Endurance](22-endurance.md) and [desktop matrix](22-desktop-verification.md). |
| [ ] | [60](#60-comparative-benchmarks) | P1 | Paired measurements cover the candidate and current Rune. | Private runs; visible measurements need an unlocked, active display. |
| [x] | [61](#61-application-driven-controls) | P2 | A separate app verifies the controls. | Implementation `3b5012d`; [Studio workflow and packaged build digest](22-controls.md#local-evidence-2026-12-12). |

Use `0d295ad` for the private performance and API baselines. `3b5012d` ties the host split,
registration replay, hidden-window retirement, text input, inspection, and app fixtures together.
Independent review caught cases that isolated tests missed: a hidden panel needed to commit
without drawing, an editor could change controller without changing focus ID, and an inspector
window could outlive the primary window's Git task. Regression checks cover those cases. Repeat
affected measurements on the candidate named in the release review.

## 50. Native accessibility

The [desktop bridge](../Sources/SerenaDesktop/DesktopWindowLoop+A11y.swift) connects native
windows to the [adapter](../Sources/SerenaA11y/AccessKitBridge.swift). An encoded update doesn't
establish delivery. The [native checks](22-native-accessibility.md) distinguish provider activation,
consumed updates and dispatched actions from a screen reader announcing and operating a control.

Attach one adapter per live window using the platform's handle and thread requirements. Send a
full initial tree on activation, then incremental updates. Route actions to the owning window,
ignore callbacks after teardown, and detach before destroying the native window. Track encoded,
headless, and natively delivered updates separately.

**Exit:** Exercise delayed activation, focus changes, a button action, two windows, and close
and reopen. Verify native delivery and an action round trip with VoiceOver on macOS, NVDA on
Windows, and Orca on Linux. Record OS, reader version, and observed behavior. A passing semantic
audit or a mock driver alone can't close this gate.

## 51. Cached subtree correctness

The [host](../Sources/SerenaUI/Hosting/AppHost.swift) installs a new map each commit. A missing named
space makes [pointer routing](../Sources/SerenaUI/Interaction/PointerArena+Routing.swift) use a zero origin.
The [lowering path](../Sources/SerenaUI/Hosting/AppHost+Lowering.swift) publishes the registrations for
both fresh and reused nodes. A cached subtree contributes once, in its current tree position.

[CachedSubtreeGestureTests](../Tests/SerenaTestingTests/CachedSubtreeGestureTests.swift) mounts
a 200 × 150 `HeadlessSession` with a 50-point sibling above an `ObservedSubtree`. It changes only
the sibling's text, settles, then drags from `(30, 70)` to `(40, 80)` in window coordinates.

| Evaluation | Builder calls so far | Named start | Named location | Translation |
| --- | ---: | --- | --- | --- |
| Fresh | 1 | `(30, 20)` | `(40, 30)` | `(10, 10)` |
| Cache hit | 1 | `(30, 20)` | `(40, 30)` | `(10, 10)` |
| Forced invalidation | 2 | `(30, 20)` | `(40, 30)` | `(10, 10)` |

The sibling edit changed pixels. The forced and reused frames were identical. The
[registration tests](../Tests/SerenaUITests/State/CachedSubtreeRegistrationTests.swift) cover ordered
publication, transferred matched sources, keyframe ownership, and sheet dismissal.

**Exit:** All three paths produce the fresh result, and the cache hit doesn't rerun the builder.
Publish registrations through one path for fresh and reused subtrees. Compare geometry, gestures,
focus, semantics, preferences, lifecycle callbacks, presentations, and URL handlers under reuse,
reordering, nesting, and removal. Check for missing, duplicated, and stale registrations.

## 52. GPU resource ownership

[LayerPlanner](../Sources/SerenaRender/LayerPlanner.swift) budgets 64 MiB for retained layers and
32 MiB for spares. Both [Metal](../Sources/SerenaMetal/MetalResources+Atlases.swift) and
[WebGPU](../Sources/SerenaGPU/WebGPURendererAtlases.swift) reconcile backing IDs on each encoded
frame. The [inventory checks](22-gpu-residency.md) include a single 4096 × 4096 RGBA16Float
texture: 128 MiB of logical storage. Counting entries cannot enforce this budget.

Make the planner and backend agree on active, retained, spare, in-flight, and evicted IDs. Track
actual allocation dimensions and pixel formats. Release evicted resources after GPU completion.
Populate buffer and texture gauges at allocation and release. Report logical GPU bytes separately
from process footprint, with per-window ownership and no double counting of shared assets.

**Exit:** On both backends, test one oversized target, many small targets, resize churn, hiding,
idle trimming, and teardown. After outstanding work completes, retained and spare allocations fit
their budgets and closed windows hold no private resources. Verify counters against backend
inventories. The steady-frame allocation benchmark alone can't prove this.

## 53. Source and test organization

The capability move `e1b9430` kept every source in its target, grouped 670 files and renamed
144 test files. SwiftPM listed the same 2,059 unique test IDs on both sides after translating
136 suite names. The largest direct Swift folder has 30 files. The [CI rule](../.github/workflows/ci.yml)
at `f46207e` checks the candidate against the [inventory](../scripts/structure-baseline.json) and
rejects raised ceilings against the base revision. The [checker tests](../Tools/Structure/Tests/StructureTests)
cover growth, reduction, and stale entries.

The initial scan covered 1,251 Swift files and 153 exception paths. A path can have several
limits. The 135 filename-family entries include the `AppHost` extensions and the `Controls`
family, not 135 oversized files. Four files met the 550-line warning threshold; the largest
was `Package.swift` at 797. The inventory also tracks function and type bodies, oversized
extensions, line widths, 24 unchecked annotations and two unsafe isolation overrides. A count
is a review trigger, not proof that an annotation is safe. The [architecture map](../ARCHITECTURE.md)
identifies the owners of mutable state.

- Group UI, text, runtime, host, and CLI files by capability within their existing targets.
  Name tests for behavior. Update discovery, CI filters, source-path checks, and links together.
- Separate layout storage from solver responsibilities and identify who owns each mutable piece
  of host and presentation state. Keep file moves separate from behavior changes.
- Enforce the [repository limits](../AGENTS.md) in CI: aim below 550 lines per file, enforce the
  800-line cap, and check bodies against the 350-line type and 80-line function limits. Flag
  directories above 35 direct source files and block growth above 50. Review repeated filename
  families, large extensions, and unchecked concurrency annotations.

**Exit:** Check in a per-path exception inventory with ceilings that can only decrease. Prove the
check rejects growth and accepts reductions. Verify test discovery and public imports after moves.

## 54. Host boundaries and public API

In the [package graph](../Package.swift), `SerenaUI` uses portable event values and service
contracts from `SerenaHostSPI`. `SerenaHost` owns SDL. `SerenaDesktop` selects and connects
live implementations. The [umbrella](../Sources/Serena/Serena.swift) exports only `SerenaCore`,
`SerenaUI`, and `SerenaDesktop`. Compare [export inventories](22-public-api.md) separately from
module compilation and dependency downloads.

**Exit:** Build `SerenaUI` in a fresh scratch directory and fail CI if it compiles concrete host,
SDL, or GPU implementations. Check compiled modules separately from downloaded artifacts.
Generate and diff the exported symbol inventory for every library product, including re-exports.
Review access levels, actor isolation, naming, and platform availability. Compile an external
consumer and migrate all affected examples, guides, and tests in the same change.

## 55. Text shaping and input

Treat bidirectional ordering, glyph shaping, and input method editor (IME) geometry as distinct
problems. In the [text trials](21-native-library-trials.md#shaping-and-bidi), both shapers reversed
digits in `A אב 12 B`. HarfBuzz changed Devanagari shaping without fixing paragraph order.

Resolve paragraph levels and reorder each wrapped line using Unicode Bidirectional Algorithm
rules. Validate the static HarfBuzz build from [Doc 20, D2](20-architecture-cleanup-simplification-and-swift-native-audit.md#9-locked-architectural-decisions)
with pinned fonts on each desktop platform. Record the backend version, supported triples,
checksums, licenses, and behavior with default traits disabled. Use locally staged artifacts
while private. If a target fails, keep the gate open rather than relying on a locally installed
library. Doc 23 handles public hosting of the verified artifacts.

The [static adapter](22-static-shaping.md) passed the seven-test hosted matrix at `b8b6c42`.
The [Unicode resolver](22-bidi.md) passed 91,707 code-point vectors and 770,241 direction
cases. A text layout uses byte-accurate cache keys; byte offset plus affinity identifies the
caret at directional boundaries and soft wraps. `VisualNavigationTests` checks pending edits,
clipboard order and canonically equivalent UTF-8 input. `TextSelectionHitTests` covers inverse
transforms and soft wraps. `EditingSelectionPaintTests` compares the painted selection, active
clause and secure-field geometry. `IMEFocusReconciliationTests` checks focus loss and replacement
of a controller at the same node.

These are independent checks. The [editor](../Sources/SerenaUI/TextInput/TextSelectionCoordinator+InputArea.swift) sends the
scrolled caret or active composition clause to the window even when the field bounds don't
change. `IMEGeometryTests` and `IMEPresentationTests` cover the geometry and presentation
handoff. They do not show where a native input method places its candidate list.

**Exit:** Pass pinned Unicode bidirectional vectors and fixtures for mixed digits, isolates,
Arabic joining, Indic clusters, and combining marks. Check selection, hit testing, caret stops,
wrapping, and clipboard order. Verify Japanese and Chinese composition, candidate placement,
commit, and cancellation in live single-line and multiline fields on each desktop OS.

## 56. Incremental layout and GPU uploads

Instrument view evaluations, nodes measured, root solves, instance bytes uploaded, and frame
times before optimizing. For eligible fixed-size subtrees, solve the affected region without a
root solve. Upload changed instance ranges on Metal and WebGPU. Fall back to full work when a
parent constraint changes, identity or ordering is uncertain, or the backend loses its baseline.

**Exit:** Compare incremental and forced-full results for a single edit in a large scene, virtual
list jumps, reordering, resize, and device reset. Match geometry, semantics, hit tests, and pixels
within the existing backend tolerances. Show fewer measured nodes and fewer uploaded bytes in
the eligible case. Verify fallback correctness and retain the allocation gate.

## 57. Production integration

The three findings have distinct production and test boundaries:

- **Code highlighting (`b30d684`).** Studio's `StudioPanes` and `StudioChromeComponents` use
  [CodeView](../Sources/SerenaCode/CodeAndDiffViews.swift). `SerenaCode` retains a
  [document](../Sources/SerenaCode/CodeHighlighting.swift) independent of materialized rows.
  [IncrementalCodeViewTests](../Tests/SerenaCodeTests/IncrementalCodeViewTests.swift) changes
  an offscreen comment opener, re-lexes 42 lines, scrolls without lexing, and checks syntax
  colors and rendered pixels. This is portable Swift, not a platform editor service.
- **Glyph masks (`d515e56`).** `SerenaRuntime.AppTextEmitter` calls `TextSystem.emitInstances`.
  The [atlas](../Sources/SerenaText/Rasterization/GlyphAtlas.swift) caches grayscale R8 masks by resolved
  mode and foreground polarity. The platform default is light stem darkening on macOS and raw
  coverage elsewhere. [GlyphAtlasSmoothingTests](../Tests/SerenaTextTests/Rasterization/GlyphAtlasSmoothingTests.swift)
  renders through SerenaRef and checks seven distinct masks plus reuse. No LCD subpixel claim.
- **Picking.** The [MCP tool](../Sources/Serena/Serena.docc/AgentInspectionAndMCP.md)
  `serena_pick_pixel` maps to `pick.pixel`. `AppHostInspectorAdapter` queries the host and
  `RetainedSceneTree` walks hit entries in reverse paint order. `SerenaRuntimeInteractionTests`
  checks the hit stack, instance ranges, and provenance on the portable pipeline. An overlap
  doesn't prove a node changed the final color. [Pixel contribution analysis](../Tests/SerenaRefTests/PixelBlame.swift)
  is internal to `SerenaRefTests`, not an inspector feature.

**Exit:** For every finding, record the owning module, production caller, regression test, and
platform scope, or the decision to remove an unused implementation or unsupported claim. Check
DocC, the examples, and the agent guides against this inventory. Don't expose test helpers solely
to count them as features.

## 58. Inspection and replay

`tree.dump` returns `windowID`, `semanticRevision`, and `needsCommit`. Supply the opaque
revision as `expectedRevision` when invoking an action. The [validator](../Sources/SerenaInspector/InspectorTreeRevision.swift)
checks it on `@AppActor` in the same turn as dispatch. On `-32001`, refresh and verify the
intended target. Don't replay an action after losing its reply. Omitting the token intentionally
allows an unguarded action; closing windows reject actions either way. `MCPRevisionTests`
covers reconnects, window recreation and ambiguous delivery.

[Doctor](../Sources/Serena/Serena.docc/GettingStarted.md) checks toolchain, manifest, runtime
preferences and packaging prerequisites without asserting a GPU or display is live. A missing
manifest produces a diagnostic and exit 1. `--capture-fixture` writes only launch settings,
the public scene and approved synthetic events. [Replay](../Sources/Serena/Serena.docc/TestingAndVerification.md)
requires a trusted fixture. Text, key and identifier-bearing events aren't accepted. Tree,
pixel and trace exports each need explicit flags and can reveal private content.
`FailureFixtureTests` compares fresh-process output, including fractional display scale and
ordered sibling exits from a delta commit.

On arm64 macOS 27.2.1, Swift 6.4.3, the `3b5012d` integration checks used separate CLI and
Showcase processes with SDL's dummy driver at 980 × 720. Pressing `pulse-meter-button` with a
fresh revision incremented the counter once. Repeating it returned `-32001` and kept the count
at one. Recreating the window on the same socket rejected the same token and left the new
counter at zero. The semantic audit reported 178 nodes, zero errors and zero warnings. This
checks the window loop and transport, not a native display. `doctor --package-path Examples --json`
returned 13 checks and exit 0. A directory without `Package.swift` returned exit 1 with a remedy.

For the separate-process replay, put `[{"at":0,"action":"click","x":70,"y":80},{"at":0.02,"action":"settle"}]`
in `actions.json` in a fresh directory. Set `app` to the absolute path of the built
`serena-settings`. Both `cmp` checks returned 0 (51,261 tree bytes and 34,318 PNG bytes).

```sh
"$app" --scene appearance-light --size 640x480 --scale 0.5 --theme light \
  --script actions.json --capture-fixture recorded.json --tree first.json --snap first.png
"$app" --replay-fixture recorded.json --tree second.json --snap second.png
cmp first.json second.json && cmp first.png second.png
```

**Exit:** Drive the CLI and MCP against a real app. Prove a stale action causes no mutation,
a fresh action runs once, and a missing prerequisite yields an actionable diagnostic. Replay a
sanitized fixture in a fresh process and compare its final tree and pixels.

## 59. Desktop integration and endurance

Exercise packaged apps on macOS, Linux (Wayland and X11), and Windows. Record the OS, backend,
display scale, and hardware for each run. Cover keyboard navigation, focus restoration, menus,
dialogs, file drops, clipboard, scrolling, multiple windows, mixed-DPI moves, and sleep and wake.
Test tray-only startup and a usable window fallback where the
[default tray driver](../Sources/SerenaDesktop/DesktopOSDrivers/SystemTray+LiveDrivers.swift)
is unavailable. Include the [live display-link check](macos-window-display-link.md).

**Exit:** Run a repeatable soak that cycles windows, navigation, images, large lists, text edits,
animations, and inspector reconnects. Set duration, warm-up, and per-platform tolerances before
running. Sample idle CPU, wakeups, process memory, logical GPU bytes, workers, and frame latency.
Show that repeated cycles return to a stable range after idle and that closed windows release
resources. Run the [starter checks](../scripts/check-starters.sh) on macOS and Linux, plus a
Windows consumer run. Record native results separately from simulated or compile-only checks.

## 60. Comparative benchmarks

Use the separate `serena-bench` repository and [Doc 13's methodology](13-cross-framework-benchmark-plan.md).
Pin the Serena candidate and current Rune revision. Use matched hardware, viewport, content,
release profiles, and backends. Run at least five alternating rounds, keep outliers, and separate
cold processes, warm frames, headless work, and on-screen presentation. Label Rune's optional
threaded presentation separately from its default path.

| Workload | Measurements |
| --- | --- |
| 5,000 reactive cards and a one-element edit | Commit latency, nodes measured, upload bytes, footprint |
| One million variable-height rows | Scroll-jump latency, retained memory |
| 120 Hz motion with application stalls | Frame intervals, missed presentations, input latency |
| Fresh launch and repeated builds | First visible window, cold build, edit-to-visible time, binary size |
| Continuous resize, window churn, hidden idle | Peak and settled process memory, logical GPU bytes, wakeups |
| Multilingual editing | Correctness, shaping time, caret and selection latency |

### Private measurement record

On an Apple M5 Pro, the candidate series used Serena `718e691` and [Rune `f2e1580e`](https://github.com/anomalyco/rune/tree/f2e1580ed65a896b214b4c039e051a341de573f1),
the upstream head at the 2026-12-13 01:11 UTC freeze. The harness was `serena-bench` at
`f989b45a618cb3a0955692f69f70e90d140f3f94` with private measurement patches. Each runtime
built from its pinned sources. Don't pool results with the `3b47d2867` control used for
Serena `7054f39`, `7841980` and `39840f9`.

For the candidate, five alternating rounds completed all 80 offscreen processes, recording
13,785 samples. Two thousand independently checked batches of 4,096 operations covered caret
and selection work. Ten clean builds used empty target directories with system and package
caches retained, ten jobs per build and one build at a time. Ten label edits changed the source
and executable digests. They measured rebuilding, not launching. Start with `FINDINGS.md`
and `REPRODUCE.md` in the private `718e691` record.

Each private archive contains raw samples, per-round and pooled summaries, build commands,
harness patches and reproduction instructions. None is a dependency or a public benchmark.

| Private record | SHA-256 |
| --- | --- |
| `phase60-private-718e691c74e9.zip` | `01867f7c2ef0f035531163d001e91dd07d351db3f3b27fe4a2076f3da5ad7c28` |
| `phase60-private-7054f39.zip` | `3e0f0f86e725e147fabac52581dd4b219aa022c0e539c15f04bbf0b10ce79ca3` |
| `phase60-private-7841980bd55a.zip` | `fb315cc6c90ea9dc8b52cf4df77158568204f0a10123029f512e13e4985af5bb` |
| `phase60-private-39840f9ace24.zip` | `21cd5271f8a64bcbcb760ce0fb66eeca175abbcc5075d71c3c962e33c9c8cb89` |
| `solver-private.tar.gz` | `3d35a352edcd4e62e422adb20aa23c899a9acce3b7d40753640fc05a9e0e336a` |
| `upload-evidence.tar.gz` | `a96888d78bf6dcdcbb89d25a9d99ac7949824d5c0262b68bb4e4f5f130687171` |
| `phase60-shaping-39840f9-3b47d28.tar.gz` | `d433a07f84e763d2a1f8608a91f66448992a8e4514167be8835188bd6dce19a0` |

For the `39840f9` reference, see `ADDENDUM.md` in that archive. Its run and two fresh Serena
comparisons completed 240 child processes. The independent archive check verified all 41,985
observations, 2,000 batch checksums and 20 build invocations. Host load rose late in the build
series. Keep the outliers, but don't attribute their duration to a framework change.

The separate `7841980` lifecycle fixtures completed 400 resizes and 50 child-window lifetimes
under occlusion. They don't measure displayed frames. The `39840f9` lifecycle trial didn't
launch: its safety check found the desktop in use. Repeat on a reserved display.

#### Investigating the retained-card regression

The 5,000-card case was slower at `7054f39` than at `0d295ad` in four of five paired runs.
Sampling the candidate pointed to reconciliation and visible-node collection. Inspecting the
optimized arm64 code for `key` and `scrollEnabled` showed each getter copying the entire
704-byte cold payload for one field. This explains work on the hot path, not the entire timing
difference. The [descriptor getters](../Sources/SerenaRuntime/Scene/RetainedNode+DescriptorCold.swift)
at `7841980` borrow the payload or a shared default. Reads don't allocate a box, invalidate a
cache token or change registration replay. `MemoryAndColdTests` and `MemoryAndRemountTests`
cover defaults, field lifetime, shared storage and mutation of a nested mask.

At `7841980`, commit p50 fell in each of five alternating pairs against `7054f39` and in each
of five against `0d295ad`. All builds retained 25,053 nodes and performed 30 group evaluations
in 30 measured commits. Evaluating one group doesn't limit reconciliation to that group.

At `39840f9`, mixed-text commit p50 fell in each matched pair against `7841980`.
The non-text animation case had a higher median paired p95, with a smaller change in the
pooled p95. Compare the per-round distributions, not only their aggregate: the slow samples
clustered in individual rounds. The workload doesn't shape text, and the data don't isolate
a font-related cause.

#### Measurement boundaries and remaining work

The retained-card commit doesn't submit a frame. A separate instrumented replay at `39840f9`
counted solver executions after cache checks in five alternating pairs. It included intrinsic
size probes and placement, not just unique nodes. The replay retained the original offscreen
mutation sequence. Realized nodes and builder evaluations aren't layout measurements.

For uploads, five pairs per case drew 1,024 visible rectangles at 512 × 512 on Metal. One edit,
all edits and no change had exact masks of 144, 147,456 and zero changed pixels. Both fixtures
used instantaneous updates. The checks covered 180 measured frames. The counters record bytes
sent to instance writers, not physical bus traffic. This is a separate workload from both
the retained-card commits and the [joint layout and upload regression](22-uploads.md#one-edit-through-both-stages).

The isolated text study included analysis and shaping but excluded line layout, rasterization,
font discovery and fallback. Both implementations used the same four pinned faces. Fourteen
inputs across six scripts matched on logical cluster ranges, glyph IDs, advances and offsets.
Five had unequal output and three lacked font coverage. Retain those eight exclusions; the
4,340 measured batches apply only to the matching inputs. Agreement is not a correctness oracle.

No positive presentation timestamp was available in the locked-display rehearsal. Repeat live
launch, edit-to-visible, input, 120 Hz presentation and resize/hidden-window trials on an
unlocked, reserved desktop. Keep the optional threaded presenter separate. Don't substitute
mapping for first visible content, driver-allocated bytes for logical GPU bytes, or an
offscreen completion interval for a missed presentation.

**Exit:** Record revisions, compiler flags, raw samples, median, tail latency, and observed
regressions. Investigate regressions against Serena's own baseline before sign-off. Winning every
comparison isn't a release requirement. Keep comparison runs private unless publication is
approved in Doc 23. Neither the framework build nor its CI may require Rune.

## 61. Application-driven controls

[Studio](22-controls.md) is a separate SwiftPM consumer using public products. The packaged app
opened a synthetic worktree, navigated a 4,110-line patch with two hunks, searched, selected text,
changed preferences, opened an inspector window, and recovered from an invalid path. The twelve
Studio tests include a gated read that outlives the primary window. Collection selection follows
a programmatic jump beyond row 100,000. The review view uses a checkbox so the preference
remains visible during inspector-driven resize. This validates composition, not every toggle
style or native screen-reader path.

**Exit:** For each demonstrated control gap, implement the smallest reusable behavior or show
how public composition solves it. Separate interaction state from styling. Verify keyboard,
pointer, accessibility, and headless behavior. Run the workflow from a packaged app without
package-only declarations. Close this phase with the evidence and a bounded list of decisions,
not an open-ended widget parity target.

## Release review

The candidate runtime revision is `718e691c74e9e7b50e20d4314a218192b3f1111f`.
`39840f9` is the reference for the hosted desktop builds and provider checks, not a hosted
pass for `718e691`. `691e9c4` contains the standalone endurance tool and test wiring. A skipped
required check stays open. Repeat affected checks if the implementation changes.

### Integration evidence

At `718e691`, the [image atlas checks](22-endurance.md#default-affinity-verification-at-718e691)
passed on Metal and WebGPU. An arm64 `swift:6.4` container with Mesa Lavapipe passed 15 focused
tests, then `swift build -j 5` and `SERENA_REQUIRE_GPU=1 swift test -j 5` (2,030 discovered
in 389 suites, 67 skips). The macOS hardware run discovered 2,072 tests in 392 suites with
eight conditional skips. All 51 external example tests and 28 macro tests passed. Strict
formatting, the 1,258-file structure scan, strict DocC, [API comparison](22-public-api.md#integrated-surface-review)
and the 120-tick [allocation gate](22-uploads.md#release-checks-at-718e691) passed. The exported
API had zero additions and zero removals relative to `39840f9`. Both [300-second runs](22-endurance.md)
used the standalone probe.

On macOS the first default run hit the 60-second `VideoRecorder` integration timeout while
other builds ran. All eight `VideoRecorderTests` passed in isolation and with ten repetitions.
A complete `swift test -j 6` rerun without competing builds passed (2,071 discovered in 392
suites, 25 skips). The timeout wasn't increased. The initial failure wasn't reproduced; don't
attribute it to host load alone. The display clock was inactive in both candidate configurations.

#### Hosted reference at `39840f9`

At `39840f9`, strict formatting, the structure check, default build and tests (2,065 discovered),
Examples (51 tests) and strict DocC passed on arm64 macOS 27.2.1 with Swift 6.4.3. The
[exported inventory](22-public-api.md#integrated-surface-review) matched exactly. The hardware
configuration discovered 2,066 tests in 390 suites with Metal, WebGPU, SDL3 and AccessKit.
It passed the full Unicode corpus and Cocoa callback checks. Eight tests skipped: five
inverse-trait cases, two opt-in consumer checks and the display-link probe (`No live NSScreen
display clock`). The [live display result](22-desktop-verification.md#supporting-checks-and-evidence)
and [process probe](21-portability-and-concurrency-audit.md#application-startup) are separate
observations. The [300-second Metal soak](22-endurance.md#measured-macos-release-run)
and [release allocation gate](22-uploads.md#release-checks-at-718e691) cover `718e691`.

At `39840f9`, [CI](https://github.com/vercel-labs/serena) passed all
five jobs, including Linux Swift 6.4 with Vulkan Lavapipe, Xcode 27, generated Linux starters,
package isolation and structural checks. [Docs](https://github.com/vercel-labs/serena)
verified the archive without deploying it. The [static shaping matrix](https://github.com/vercel-labs/serena)
passed all four platforms. Both [provider jobs](https://github.com/vercel-labs/serena)
passed on the first attempt at this revision. These are provider actions, not speech tests.
[Windows CI](https://github.com/vercel-labs/serena) passed the external
Studio build, portable package render, release benchmark and strict compilation of 21 test
targets. The benchmark wasn't the [Windows soak](22-endurance.md#runner-and-evidence-requirements).
Windows didn't run the full Swift Testing suite or an allocation audit.

#### Verification tool at `691e9c4`

The [standalone endurance command](22-endurance.md#runner-and-evidence-requirements) is opt-in.
The default manifest exposes no additional product. The exported API snapshot still matched
all 7,288 records. On arm64 macOS, strict formatting, the default build and `swift test -j 6`
passed (2,067 discovered tests, 390 suites). This run had a live display clock and exercised
the nonactivating panel: `tracking=3, resizing=3`. The six endurance checks include negative
cases for an absent GPU owner and either missing balance. The structure scan covered 1,256
Swift files with 153 exception paths. The manifest ceiling decreased to 789 lines.

Hosted [CI](https://github.com/vercel-labs/serena) and the
[manual soak](https://github.com/vercel-labs/serena) were blocked
before their first steps. Neither run verified the tool. On 2026-12-14, the hosted
[Linux and Windows offscreen runs](22-endurance.md#hosted-release-runs) verified it at
`ebb880b`. Repeat hosted CI and the manual endurance workflow on the candidate revision before
signing off.

#### Reproducibility checks

The [reference CI](https://github.com/vercel-labs/serena) at `7054f39`
packaged and verified the Linux static Swift benchmark and the signed macOS Studio bundle.
Linux reported zero net bytes; block and cumulative counters were unavailable. macOS reported
zeros for all four counters. `61221dc` keeps all 48 reference pixel samples in a loop that
Swift 6.4.3 can optimize. The ten release `PixelBlameTests` passed. `9c11960` isolates watcher
descriptor accounting from parallel inspector listeners, requiring an exact return to baseline.

Once hosted runners are available, check the current source revision against the [integration
commands](../PLAN.md#integration-checks). Require automatic CI and the docs archive, then run
the manual workflows on that same revision. Verify each run's `headSha`, step outcomes, test
counts and measured output. A queued job, a skipped check or a workflow dispatch isn't a pass.

```sh
gh workflow run windows.yml --ref main
gh workflow run shaping.yml --ref main
gh workflow run accessibility.yml --ref main -f platform=both
gh workflow run endurance.yml --ref main
```

### Approval

- [ ] All twelve phases have evidence and no unresolved review blockers.
- [ ] `718e691` passes the [integration checks](../PLAN.md#integration-checks), including
      strict formatting, framework and external consumer tests, macros, DocC, GPU checks, and
      allocation budgets. Record Linux and macOS CI and the manual Windows run for that revision.
- [ ] The native accessibility, IME, display, and soak records identify real hardware or sessions.
      The support matrix and release claims match verified behavior.
- [ ] A maintainer records the approved candidate SHA, review date, and evidence links here.

Only then start [Doc 23, stage 0](23-going-public-and-self-hosted-binaries-plan.md#stage-0-pre-launch-prep-while-still-private).
That runbook owns repository transfer, visibility, release version, public artifact hosting,
anonymous installation checks, and publishing. This roadmap doesn't authorize those actions.
