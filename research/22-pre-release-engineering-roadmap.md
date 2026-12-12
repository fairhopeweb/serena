# 22: Pre-release engineering roadmap

**Decision:** Complete phases 50–61 while Serena is private. All twelve phases block the first
public release. Priority sets the order of work, not whether a phase is optional. The
[public launch runbook](23-going-public-and-self-hosted-binaries-plan.md) starts after
[release review](#release-review). [Swift hot reload](24-live-swift-hot-reloading-plan.md)
is post-launch work.

**Status:** Scope approved. No phase has passed yet. Mark a phase complete only when an
independent reviewer can reproduce the result from the linked evidence.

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
| [ ] | [50](#50-native-accessibility) | P0 | Screen readers receive window trees and can invoke actions. | Pending |
| [ ] | [51](#51-cached-subtree-correctness) | P0 | A cache hit preserves the behavior of a fresh evaluation. | Pending |
| [ ] | [52](#52-gpu-resource-ownership) | P0 | Both GPU backends enforce byte budgets on backing resources. | Pending |
| [ ] | [53](#53-source-and-test-organization) | P0 | CI enforces structural limits and prevents exceptions from growing. | Pending |
| [ ] | [54](#54-host-boundaries-and-public-api) | P1 | Portable UI builds without the concrete host. Export changes are reviewable. | Pending |
| [ ] | [55](#55-text-shaping-and-input) | P1 | Layout, editing, and native input methods agree on text positions. | Pending |
| [ ] | [56](#56-incremental-layout-and-gpu-uploads) | P1 | Local edits avoid unnecessary layout and uploads without changing output. | Pending |
| [ ] | [57](#57-production-integration) | P1 | Each advertised capability has a production caller and a behavior test. | Pending |
| [ ] | [58](#58-inspection-and-replay) | P1 | Agents can reject stale actions, diagnose a setup, and replay failures. | Pending |
| [ ] | [59](#59-desktop-integration-and-endurance) | P1 | Packaged apps pass native interaction and resource recovery checks. | Pending |
| [ ] | [60](#60-comparative-benchmarks) | P1 | Paired measurements cover the release candidate and current Rune. | Pending |
| [ ] | [61](#61-application-driven-controls) | P2 | An external application validates the controls needed for its workflow. | Pending |

Keep phases 50–53 free of new product features. Capture the performance baseline before changing
rendering. Start the external application fixture early enough to inform phases 54–59. Repeat
any affected measurements after phase 61 so the release review covers the candidate that will ship.

## 50. Native accessibility

The [desktop bridge](../Sources/SerenaDesktop/DesktopWindowLoop+A11y.swift) submits semantic trees,
but only tests call `attachNativeAdapter` at the audit revision. The
[adapter](../Sources/SerenaA11y/AccessKitBridge.swift) can return an encoded update even when
[the native driver](../Sources/SerenaA11y/AccessKitNativeOpCoordinator.swift) reports no delivery.

Attach one adapter per live window using the platform's handle and thread requirements. Send a
full initial tree on activation, then incremental updates. Route actions to the owning window,
ignore callbacks after teardown, and detach before destroying the native window. Track encoded,
headless, and natively delivered updates separately.

**Exit:** Exercise delayed activation, focus changes, a button action, two windows, and close
and reopen. Verify native delivery and an action round trip with VoiceOver on macOS, NVDA on
Windows, and Orca on Linux. Record OS, reader version, and observed behavior. A passing semantic
audit or a mock driver alone can't close this gate.

## 51. Cached subtree correctness

The [reuse path](../Sources/SerenaUI/AppHost+Lowering.swift) replays preferences and handlers but
omits named coordinate spaces. [The host](../Sources/SerenaUI/AppHost.swift) installs a new map
each commit. [Pointer routing](../Sources/SerenaUI/PointerArena+Routing.swift) uses a zero origin
when a registration is missing.

Turn the audit probe into a regression test. In a 200 × 150 `HeadlessSession`, place a 50-point
sibling above an `ObservedSubtree` containing a named space and a draggable view. Change only the
sibling's text, settle, and drag from `(30, 70)` to `(40, 80)` in window coordinates.

| Evaluation | Named start | Named location | Translation |
| --- | --- | --- | --- | --- |
| Fresh | `(30, 20)` | `(40, 30)` | `(10, 10)` |
| Cache hit observed in the audit | `(30, 70)` | `(40, 80)` | `(10, 10)` |
| Forced invalidation | `(30, 20)` | `(40, 30)` | `(10, 10)` |

**Exit:** All three paths produce the fresh result, and the cache hit doesn't rerun the builder.
Publish registrations through one path for fresh and reused subtrees. Compare geometry, gestures,
focus, semantics, preferences, lifecycle callbacks, presentations, and URL handlers under reuse,
reordering, nesting, and removal. Check for missing, duplicated, and stale registrations.

## 52. GPU resource ownership

[LayerPlanner](../Sources/SerenaRender/LayerPlanner.swift) budgets 64 MiB for retained layers and
32 MiB for spares. [Metal](../Sources/SerenaMetal/MetalResources+Atlases.swift) and
[WebGPU](../Sources/SerenaGPU/WebGPURendererAtlases.swift) skip pruning at 32 or fewer cached
targets. One 4096 × 4096 RGBA16Float texture represents 128 MiB of logical storage. Counting
entries cannot enforce a byte budget.

Make the planner and backend agree on active, retained, spare, in-flight, and evicted IDs. Track
actual allocation dimensions and pixel formats. Release evicted resources after GPU completion.
Populate buffer and texture gauges at allocation and release. Report logical GPU bytes separately
from process footprint, with per-window ownership and no double counting of shared assets.

**Exit:** On both backends, test one oversized target, many small targets, resize churn, hiding,
idle trimming, and teardown. After outstanding work completes, retained and spare allocations fit
their budgets and closed windows hold no private resources. Verify counters against backend
inventories. The steady-frame allocation benchmark alone can't prove this.

## 53. Source and test organization

At the audit revision, `SerenaUI` has 176 Swift files in one directory. `LayoutStore` spans 24
extensions in 18 files. Of 371 Swift files in `Tests/`, 141 have phase or wave numbers in their
names. Small files alone don't tell a contributor where behavior lives.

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

`SerenaUI` imports both `SerenaHostSPI` and the concrete `SerenaHost` in the
[package graph](../Package.swift). Move portable event values and service contracts into the
interface layer. Keep SDL and OS drivers behind it. `SerenaDesktop` selects and connects live
implementations. Keep the [umbrella](../Sources/Serena/Serena.swift) limited to `SerenaCore`,
`SerenaUI`, and `SerenaDesktop`.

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

Send the scrolled caret or active composition clause to the native window, including when the
[field bounds](../Sources/SerenaUI/AppHost+Window.swift) don't change.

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

For each capability, trace a public entry point through a real consumer to the observed result.
Track test helpers separately. Prioritize these audit findings:

- Feed [CodeView](../Sources/SerenaCode/CodeAndDiffViews.swift) from the
  [incremental document](../Sources/SerenaCode/CodeTokenizer+Incremental.swift). Edit a multiline
  comment and verify highlighting below the viewport after scrolling.
- Verify the glyph atlas uses the selected smoothing mode. Either exercise LCD filtering in the
  actual raster path on supported displays or remove the unused path and narrow the claim.
- Distinguish paint-order picking from [pixel contribution analysis](../Tests/SerenaRefTests/PixelBlame.swift).
  Keep the latter explicitly test-only unless a supported inspector path can demonstrate it.

**Exit:** For every finding, record the owning module, production caller, regression test, and
platform scope, or the decision to remove an unused implementation or unsupported claim. Check
DocC, the examples, and the agent guides against this inventory. Don't expose test helpers solely
to count them as features.

## 58. Inspection and replay

Return a window identity and semantic revision with inspected trees. Let a client supply the
expected revision with an action. Validate it on `@AppActor` immediately before dispatch, reject
stale or pending state without side effects, and tell the client how to refresh. Cover reconnects
and window recreation so a reused node ID cannot target a different window.

Add `serena doctor` for toolchain, platform, dependency, backend, and packaging diagnostics.
Make failure captures opt-in. Include a versioned manifest, viewport, theme, deterministic input
sequence, and the minimum tree, image, and trace data needed for replay. Exclude sensitive input
and private content by default, including rendered pixels.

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

**Exit:** Record revisions, compiler flags, raw samples, median, tail latency, and observed
regressions. Investigate regressions against Serena's own baseline before sign-off. Winning every
comparison isn't a release requirement. Keep comparison runs private unless publication is
approved in Doc 23. Neither the framework build nor its CI may require Rune.

## 61. Application-driven controls

Use a separate SwiftPM consumer that imports only public products. A Git review workflow is a
good test: open a repository, navigate a large diff, search, select text, change preferences,
open another window, and recover from an I/O error. Record where the app needs a workaround.

**Exit:** For each demonstrated control gap, implement the smallest reusable behavior or show
how public composition solves it. Separate interaction state from styling. Verify keyboard,
pointer, accessibility, and headless behavior. Run the workflow from a packaged app without
package-only declarations. Close this phase with the evidence and a bounded list of decisions,
not an open-ended widget parity target.

## Release review

For each phase, attach the implementing revision, test or reproduction, platform and backend,
measured result, and independent review to its checklist row. A skipped required check stays open.
If a revision changes an earlier result, rerun the affected checks before signing off.

- [ ] All twelve phases have evidence and no unresolved review blockers.
- [ ] The candidate passes the [integration checks](../PLAN.md#integration-checks), including
      strict formatting, framework and external consumer tests, macros, DocC, GPU checks, and
      allocation budgets. Record Linux and macOS CI and the manual Windows run for that revision.
- [ ] The native accessibility, IME, display, and soak records identify real hardware or sessions.
      The support matrix and release claims match verified behavior.
- [ ] A maintainer records the approved candidate SHA, review date, and evidence links here.

Only then start [Doc 23, stage 0](23-going-public-and-self-hosted-binaries-plan.md#stage-0-pre-launch-prep-while-still-private).
That runbook owns repository transfer, visibility, release version, public artifact hosting,
anonymous installation checks, and publishing. This roadmap doesn't authorize those actions.
