# Testing and visual verification

Write fast, deterministic `Swift Testing` suites that render Serena views offscreen, replay synthetic input, compose animation contact sheets, diff pixels, blame individual pixels, and audit accessibility.

## Mounting views with HeadlessSession and Swift Testing

Serena uses `Swift Testing` (`import Testing`, `@Suite`, `@Test`, `#expect`) exclusively. Mount any ``View`` in an `@AppActor` test with ``/SerenaTooling/HeadlessSession`` to render settled PNGs, drive semantic actions, inspect layout explanations, and assert accessibility trees:

```swift
import Serena
import SerenaTooling
import Testing

@Suite("Counter Visual & Semantic Verification")
struct CounterVerificationTests {
  @Test("Pressing increment updates semantic text and rendered pixels")
  @AppActor
  func incrementUpdatesPixelsAndTree() async throws {
    let session = try await HeadlessSession(width: 640, height: 400, theme: .light) {
      CounterView()
    }
    _ = try await session.settle()

    let before = try await session.framebuffer()
    let pressed = try await session.press(id: "increment-button")
    #expect(pressed)
    _ = try await session.settle()

    let after = try await session.framebuffer()
    let diff = PixelDiff.compare(before, after)
    #expect(diff.mismatchedPixels > 0)

    let png = try await session.snapPNG()
    #expect(Array(png.prefix(8)) == [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

    let tree = try await session.treeJSON(includeProvenance: true, includeBounds: true)
    #expect(tree.contains("Count: 1"))

    let explanation = try await session.explainLayout(key: "increment-button")
    #expect(explanation != nil)
  }
}
```

Run tests locally with `swift test`, or require a real Metal or Lavapipe Vulkan adapter with `SERENA_REQUIRE_GPU=1 swift test`.

## Deterministic input replay with ScriptReplay

Use ``/SerenaTooling/ScriptReplay`` to execute repeatable multi-step user journeys on ``VirtualClock`` (both inside `Swift Testing` and via `--script <file.json>` on any ``/SerenaTooling/ToolingApp``):

```json
[
  { "at": 0.0, "action": "focus", "id": "search-input" },
  { "at": 0.05, "action": "type", "text": "SerenaMetal" },
  { "at": 0.12, "action": "press", "id": "apply-filter" },
  { "at": 0.25, "action": "settle" }
]
```

Supported script actions include `click`, `move`, `press`, `focus`, `type`, `key`, `scroll`, `resize`, `theme`, and `settle`.

## Animation contact sheets with ContactStripComposer

When debugging transitions, springs, or hover micro-interactions, tile sequential `RGBA8Framebuffer` frames into a single grid image using ``/SerenaTooling/ContactStripComposer`` (or CLI `--strip out.png --frames 12 --cols 4`):

```swift
let strip = try ContactStripComposer.compose(frames, columns: 4)
let pngBytes = try PNGCodec.encode(strip)
```

In live agent sessions, invoke the `serena_capture_strip` MCP tool to inspect the contact sheet directly as an image.

## Pixel regression testing with PixelDiff and blamePixel

- **``/SerenaTooling/PixelDiff``**: Compares two `RGBA8Framebuffer` snapshots (or decoded PNGs) and reports `maxChannelDelta`, `mismatchedPixels`, `rmse`, and optional visual diff buffers. Use it to gate golden snapshots (typically `maxChannelDelta <= 1` on `SerenaMetal` and `<= 2` on Vulkan/Lavapipe) or prove an interaction produced a real visual change.
- **`TiledRasterizer.blamePixel(...)`**: Evaluates back-to-front pixel compositing attribution at `(x, y)` on the CPU reference oracle (``/SerenaTooling/TiledRasterizer``), returning a `PixelBlameReport` listing every `GPUInstance`, `PrimitiveKind`, clip flag, effective alpha, and `provenanceID` that contributed to that pixel. Use `blamePixel` whenever a pixel diff shows an unexpected blend or clipping seam.

## Automated accessibility auditing with serena_a11y_audit

Every UI change should pass `serena_a11y_audit` (JSON-RPC `a11y.audit`), which scans the live ``SemanticTree`` and flags:

- Interactive controls (`Button`, `Toggle`, `TextField`, `Slider`, `Picker`) missing readable accessibility labels.
- Duplicate `.id(...)` keys that break deterministic automation and focus addressing.
- Interactive hit targets smaller than `24x24` logical pixels.
- Focusable nodes with broken or unreachable focus order.

Attach stable kebab-case `.id("...")` and `.accessibilityLabel("...")` modifiers to interactive controls as you build views so both `HeadlessSession` tests and MCP tools remain resilient to layout changes.

## See also

- <doc:AgentInspectionAndMCP>
- <doc:AnimationsAndGestures>
- <doc:TroubleshootingAndPerformance>
