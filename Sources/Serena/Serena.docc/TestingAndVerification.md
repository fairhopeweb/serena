# Testing and visual verification

Write fast, deterministic `Swift Testing` suites that render Serena views offscreen, replay synthetic input, compose animation contact sheets, diff pixels, and audit accessibility.

## Mounting views with HeadlessSession and Swift Testing

Add the `Serena` and `SerenaTesting` products to your Swift Testing target. Add `SerenaRender`
for `PixelDiff` and `PNGCodec`. The following test also depends on the `HelloSerena`
executable target and uses `CounterView` from <doc:GettingStarted>. Mount the view
on `@AppActor` with ``/SerenaTesting/HeadlessSession``, then compare the pixels and semantic tree
before and after pressing the button:

```swift
import Serena
import SerenaRender
import SerenaTesting
import Testing
@testable import HelloSerena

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

Run tests locally with `swift test`. In the Serena checkout, `SERENA_REQUIRE_GPU=1 swift test` requires a GPU adapter for GPU suites.

## Deterministic input replay with ScriptReplay

Use ``/SerenaTesting/ScriptReplay`` to execute repeatable multi-step user journeys on ``VirtualClock`` (both inside `Swift Testing` and via `--script <file.json>` on any ``/SerenaAppTooling/ToolingApp``):

```json
[
  { "at": 0.0, "action": "focus", "id": "search-input" },
  { "at": 0.05, "action": "type", "text": "SerenaMetal" },
  { "at": 0.12, "action": "press", "id": "apply-filter" },
  { "at": 0.25, "action": "settle" }
]
```

Supported script actions include `click`, `move`, `press`, `focus`, `type`, `key`, `scroll`, `resize`, `theme`, and `settle`.

## Reproduce a failure with a headless fixture

Use `--capture-fixture` to save a test case that another developer can replay without the
original script. Use a public scene with synthetic data and replay only trusted fixtures.
Pointer events can trigger app actions. Review screenshots, trees, and traces for private
content before sharing them.

1. From the Serena checkout root, save this script as `resize.json`:

   ```json
   [
     { "at": 0, "action": "resize", "width": 960, "height": 720 },
     { "at": 0.1, "action": "theme", "theme": "dark" },
     { "at": 0.2, "action": "settle" }
   ]
   ```

2. Run the Showcase app's `primitives` scene. Use distinct paths for the script, fixture,
   and output files, even on case-sensitive file systems. Fixtures support only the light
   and dark presets. If your scene has a custom theme, capture with `--theme light` or
   `--theme dark` to override it. Otherwise capture fails before writing the fixture.

   ```sh
   swift run --package-path Examples serena-showcase --scene primitives \
     --script resize.json --capture-fixture resize.fixture.json --snap capture.png
   ```

   The app writes the fixture before mounting the view. The JSON contains a versioned
   manifest with the scene and capture settings, plus the parsed events. It doesn't record
   a live session, app state, or output paths.

3. Replay the fixture with the same app and compare `replay.png` with `capture.png`:

   ```sh
   swift run --package-path Examples serena-showcase \
     --replay-fixture resize.fixture.json --snap replay.png
   ```

   Replay takes the scene, size, scale, theme, and timing from the fixture. Don't repeat
   the capture options or pass app-specific arguments. Use `--snap` or `--tree` for fresh
   artifacts. Use `--trace` on both runs or neither. If the scene defaults no longer match
   the manifest, check the app revision or recapture the fixture.

Fixtures accept `click`, `move`, `scroll`, `resize`, `theme`, and `settle`. Use `--script`
without fixture capture for `press`, `focus`, `type`, or `key`.

| Fixture input | Limits |
| --- | --- |
| Scene name | 1 to 128 ASCII letters, digits, hyphens, or underscores |
| Script and fixture | Regular UTF-8 JSON files, at most 1 MiB each |
| Events | 1 to 1,024 events, with timestamps and `--at` between 0 and 60 seconds |
| Pointer coordinates and scroll deltas | Each `x`, `y`, `dx`, and `dy` must be within ±16,384 points |
| `settle` events | Up to 2,400 `maxFrames` in total, with a default of 240 per event |
| Viewport, including `resize` | At most 4,096 × 4,096 in both logical points and backing pixels |
| `--scale` and `--fps` | Scale from 0.25 to 4 and frame rate from 1 to 240 |

## Animation contact sheets with HeadlessSession

After triggering an animation in a `HeadlessSession`, call `captureStrip` before `settle()`.
This example captures 12 frames at the default 30 frames per second and returns the PNG bytes
for a contact sheet with four columns:

```swift
let pngBytes = try await session.captureStrip(frames: 12, columns: 4)
```

To save a contact sheet with these settings, pass `--strip out.png --frames 12 --cols 4 --fps 30`
to a `ToolingApp` executable. In a live session, use the
`serena_capture_strip` MCP tool to inspect the contact sheet as an image.

For a video, install `ffmpeg` on `PATH` and pass `--video out.mp4 --frames 60 --fps 30` to
an executable that uses `ToolingApp`. To encode your own array of same-size `RGBA8Framebuffer`
values, import `SerenaAppTooling` and use `VideoRecorder`. `HeadlessSession` doesn't require
FFmpeg or the tooling product.

## Pixel regression testing with PixelDiff

Compare two `RGBA8Framebuffer` snapshots of the same width and height with
`PixelDiff.compare(_:_:channelTolerance:)`. The result reports `maxChannelDelta`,
`mismatchedPixels`, `meanAbsError`, and `psnr`. A pixel counts as a mismatch if any channel's
absolute difference exceeds the tolerance. The default tolerance is `0`. Choose a tolerance
for your backend and workload when comparing against a stored baseline.

## Automated accessibility auditing with serena_a11y_audit

Every UI change should pass `serena_a11y_audit` (JSON-RPC `a11y.audit`), which scans the live `SemanticTree` and flags:

- Interactive controls (`Button`, `Toggle`, `TextField`, `Slider`, `Picker`) missing readable accessibility labels.
- Duplicate `.id(...)` keys that break deterministic automation and focus addressing.
- Interactive hit targets smaller than `24x24` logical pixels.
- Focusable nodes with broken or unreachable focus order.

Attach stable kebab-case `.id("...")` and `.accessibilityLabel("...")` modifiers to interactive controls as you build views so both `HeadlessSession` tests and MCP tools remain resilient to layout changes.

## See also

- <doc:AgentInspectionAndMCP>
- <doc:AnimationsAndGestures>
- <doc:TroubleshootingAndPerformance>
