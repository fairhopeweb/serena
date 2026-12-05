# 05 — Agent-Native Verification, Provenance, & Live `SwiftNIO` Inspector

## 1. Philosophy: Visual + Semantic + Temporal Determinism

A screenshot alone cannot tell a coding agent *why* a button clipped, which constraint collapsed a column to `0 px`, which Swift line emitted a rectangle, or whether a spring popped on retarget. Following Rune's `research/09-agent-native-and-perf-targets.md` and `research/14-research-determinism-verification.md`, Serena treats **observability as a core runtime layer**, not an external test harness.

## 2. Headless Execution Contract (Phase 1)

Every Serena executable supports built-in deterministic headless modes (always compiled in debug; opt-in trait in release):

| Flag | Output | Mechanism |
|---|---|---|
| `--snap OUT.png` | Deterministic RGBA PNG at `--at T` | Same `@AppActor`/`@RenderActor` pipeline driven by `VirtualClock` into `SerenaRef` or offscreen WebGPU |
| `--tree OUT.json` | Semantic + layout + spring + `#fileID:#line` provenance JSON | Unified semantic model shared with `accesskit-c` |
| `--script FILE.json` | Replay timestamped pointer/key/IME/resize events | Deterministic `VirtualClock` stepping |
| `--trace OUT.jsonl` | Per-frame rects, velocities, opacity, commit causes | Motion-lint continuity & zero-hitch assertions |
| `--strip OUT.png` / `--video OUT.mp4` | Contact-sheet PNG or ffmpeg video | `swift-subprocess` 1.0 piping raw RGBA frames to `ffmpeg` |
| `--settle` | Advance until layout observers and springs settle | Explicit quiescence check before capture |

Every replay artifact embeds a **manifest header**: Serena git rev, Swift version, backend (`SerenaRef` vs `WebGPU/Vulkan`/`Metal`), viewport, scale, color space, font hashes, locale, and `VirtualClock` seed.

## 3. Going Beyond Rune: Embedded Live Agent Inspector (`SwiftNIO`)

Rune's `PLAN.md` §6 lists a live inspector socket and pixel-to-`file:line` provenance buffer as future Milestone M8 work. Because Serena leans on the **Swift-on-Server** stack, we can embed a lightweight, zero-polling **`SwiftNIO` Unix Domain Socket (and optional loopback WebSocket) inspector daemon** directly in dev/debug builds (`SERENA_INSPECTOR_SOCK`):

- **Protocol**: JSON-RPC 2.0 (trivially bridged to an MCP server or direct CLI `serena inspect ...`).
- **Live query surface**:
  - `tree.dump(rootID?, includeLayout: Bool, includeProvenance: Bool)` -> compact semantic tree with exact `SourceProvenance` (`Module/File.swift:42:9`).
  - `pick.pixel(x, y)` -> returns the exact hit-tested node stack, painted `GPUInstance` indices, computed styles, and `SourceProvenance` for any pixel on screen.
  - `layout.explain(nodeID)` -> explains why `LayoutStore` chose a node's final `(x, y, w, h)` (available space, min/max clamps, flex grow/shrink redistribution).
  - `motion.inspect(nodeID)` -> current vs target values, instantaneous velocity, settling ETA on `@RenderActor`.
  - `input.dispatch(...)` / `action.invoke(nodeID, action)` -> inject semantic clicks, text, scrolls, or synthetic pointer gestures into a live running app.
  - `knob.list` / `knob.set` -> live-tune `@Knob`-annotated constants without recompiling.
  - `capture.png(nodeID?)` -> grab a full-window or subtree PNG straight from the running process.

## 4. Native `Swift Testing` Visual & Motion Assertions

Using Swift 6.3/6.4's `Swift Testing` improvements (warning issues, test cancellation, and native **image attachments**), agent-written UI tests run directly inside `swift test` on Linux CI:

```swift
@Test("Switch animates smoothly without popping on mid-flight retarget")
func switchRetarget() async throws {
  let session = HeadlessSession(size: (400, 300), scale: 2) { LightSwitchView(model: model) }
  await session.press(id: "switch")
  await session.advance(by: .milliseconds(80))
  await session.press(id: "switch") // retarget mid-flight

  let trace = await session.recordTrace(for: .milliseconds(400), fps: 120)
  #expect(trace.maxVelocityJump(id: "knob") < 1e-3)
  #expect(trace.steadyFrameAllocations == 0)
}
```

## 5. Planned Spike 06 (Phase 1/4 Bridge)

Before adding `SwiftNIO` to `Package.swift`, verify in Spike 06:
- Binary size and incremental build impact of adding `NIOCore` + `NIOPosix` + `ServiceLifecycle` behind a SwiftPM package trait (`inspector`, enabled in debug/dev, strippable in minimal release/Wasm builds).
- End-to-end round-trip latency (< 1 ms) for an agent querying `tree.dump` over a Unix Domain Socket while `@RenderActor` maintains 120 Hz.
