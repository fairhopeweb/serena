# Agent inspection, macros, and MCP

Inspect, drive, profile, and verify Serena applications deterministically using the opt-in `SerenaTooling`, `SerenaInspector`, and `SerenaMacros` products together with `serena dev` and the `serena mcp` stdio bridge.

## Deterministic headless CLI verification

Add `.product(name: "SerenaTooling", package: "serena")` alongside `Serena` to launch applications with `SerenaAppRunner`. Every executable launched through `SerenaAppRunner` accepts `CLIArgs` flags for repeatable capture, input replay, and scene discovery:

| Flag | Purpose |
| --- | --- |
| `--snap OUT.png` | Write a deterministic RGBA8 PNG screenshot |
| `--tree OUT.json` | Write the semantic accessibility tree with layout bounds and `#fileID:#line` provenance |
| `--script FILE.json` | Replay timestamped synthetic input events on `VirtualClock` (`ScriptReplay`) |
| `--trace OUT.jsonl` | Export a motion-lint JSONL trace |
| `--strip OUT.png` | Compose a tiled contact-sheet PNG across `--frames` and `--cols` |
| `--video OUT.mp4` | Encode raw RGBA8 frames to `.mp4`, `.mov`, or `.webm` via `ffmpeg` (`Subprocess` 1.0) |
| `--at SECONDS` | Advance `VirtualClock` to `SECONDS` before capture |
| `--settle` | Advance frames until springs, animations, and commits settle |
| `--size WxH`, `--scale N` | Configure logical viewport size (default `800x600`) and backing scale (default `1.0`) |
| `--theme light\|dark`, `--fps N` | Select semantic color scheme and capture frame rate (default `60`) |
| `--scene NAME`, `--list-scenes` | Select a registered scene or print registered scenes as JSON |
| `--hot-tokens PATH` | Apply and live-watch JSON theme token overrides (`TokenPatchLoader`) |
| `--window`, `--headless` | Force interactive window mode or deterministic headless mode |
| `--inspector-sock PATH` | Serve the live `SerenaInspector` JSON-RPC server on Unix domain socket `PATH` |

Capture a settled screenshot and tree after replaying a synthetic interaction script:

```bash
swift run serena-showcase \
  --scene primitives \
  --script tests/click-flow.json \
  --snap /tmp/primitives.png \
  --tree /tmp/primitives.json \
  --settle
```

`--script` accepts a JSON array (or `{"events": [...]}`) of timestamped events supporting `click`, `move`, `press`, `focus`, `type`, `key`, `scroll`, `resize`, `theme`, and `settle`:

```json
[
  { "at": 0.0, "action": "focus", "id": "search-input" },
  { "at": 0.05, "action": "type", "text": "Metal" },
  { "at": 0.1, "action": "press", "id": "increment-button" },
  { "at": 0.2, "action": "settle" }
]
```

## Live `SerenaInspector` JSON-RPC server

`SerenaInspector` embeds a `SwiftNIO` (`NIOPosix`) + `ServiceLifecycle` newline-framed JSON-RPC server (`InspectorServer`) bound to a Unix domain socket (`--inspector-sock /tmp/serena.sock`) or loopback TCP. Combine `--window` with `--inspector-sock` to inspect and drive an interactive desktop window live:

```bash
swift run serena-showcase --window --inspector-sock /tmp/serena.sock
```

`AppHostInspectorAdapter` exposes 12 JSON-RPC methods:

| Method | Parameters | Result |
| --- | --- | --- |
| `inspector.ping` | `{}` | Protocol version, viewport dimensions, scale, `frameCount`, and `needsCommit` |
| `tree.dump` | `includeProvenance`, `includeBounds` (optional booleans) | Full `SemanticTree` JSON with roles, labels, states, layout rects, and `#fileID:#line` provenance |
| `capture.png` | `flush` (optional boolean, default `true`) | Base64-encoded PNG framebuffer (`width`, `height`, `byteCount`, `data`) |
| `action.invoke` | `key` or `nodeID`, `action`, optional `value`, `commit`, `recordTrace` | Executes a semantic action (`press`, `focus`, `blur`, `setValue`, `select`, `scrollIntoView`, `increment`, `decrement`, `expand`, `collapse`, `showContextMenu`) |
| `input.dispatch` | `kind` (`click`, `move`, `key`, `scroll`), coordinates/key fields, optional `modifiers`, `timestamp`, `commit` | Injects synthetic pointer, keyboard, or scroll `HostEvent`s |
| `knob.list` | `{}` | Enumerates all registered knobs with `id`, `type`, `value`, `min`, `max`, `description`, and `provenance` |
| `knob.set` | `id`, `value`, optional `commit` | Validates bounds, mutates the knob, invalidates subtrees, and optionally commits |
| `layout.explain` | `key` or `nodeID` | Returns `LayoutExplanation` (`display`, available size, `intrinsicSize`, `clampedByMinMax`, `flexDelta`, `finalRect`, `reason`) |
| `pick.pixel` | `x`, `y` | Paint-order hit test returning overlapping hits with `nodeID`, `key`, `role`, `label`, `rect`, `instanceRange`, and `provenance` |
| `motion.inspect` | Optional `key` or `nodeID` | Active animation count, mounted/exiting motion nodes, frame count, and hitch status |
| `trace.export` | `{}` | Motion-lint JSONL trace and `frameCount` |
| `perf.metrics` | Optional `recentLimit` (0 to 120), `reset` | 120-frame `FrameProfileSummary` (`p50TotalMs`, `p95TotalMs`, lower/layout/encode/upload/submit/readback p50s, draw/layer/instance averages, `adapterName`, `backendKind`, `supportsTimestampQueries`, `residentBytes`, and optional `recentFrames`) |

Example request and response over the Unix domain socket:

```json
{"jsonrpc":"2.0","id":1,"method":"layout.explain","params":{"key":"increment-button"}}
```

```json
{"jsonrpc":"2.0","id":1,"result":{"nodeID":"42","layoutNodeID":4,"display":"flex","availableWidth":800,"availableHeight":600,"intrinsicSize":{"width":118,"height":36},"clampedByMinMax":false,"flexDelta":0,"finalRect":{"x":341,"y":282,"width":118,"height":36},"reason":"flex item sized from intrinsic content"}}
```

## Compile-time macros: `@SerenaKnob`, `@SerenaScene`, and `#shaderABI`

`SerenaMacros` eliminates boilerplate when exposing scenes, live-tunable parameters, and GPU structs to the inspector and test suites:

- **`@SerenaKnob(id:min:max:label:)`**: Generates a compile-time `KnobDescriptor` peer (`static var __serenaKnob_<property>`) capturing bounds and call-site `SourceProvenance` for registration in `InspectorKnobStore`.
- **`@SerenaScene(name:description:)`**: Generates `static var serenaSceneDescriptor: SceneDescriptor` on a `struct`, `enum`, or `class` for `SceneRegistry`, `--scene`, and `--list-scenes` discovery without platform-specific linker sections.
- **`#shaderABI(of:expectedBytes:expectedAlignment:)`**: Produces a `ShaderABICheck` verifying Swift `MemoryLayout` size, stride, and alignment against GPU shader ABI expectations.

```swift
import Serena
import SerenaInspector
import SerenaMacros

struct PanelKnobs: Sendable {
  @SerenaKnob(id: "panel.radius", min: 4, max: 28, label: "Card Radius")
  var cardRadius: Float = 12

  func register(into store: InspectorKnobStore) {
    let k = Self.__serenaKnob_cardRadius
    store.registerFloat(
      id: k.id,
      value: Double(cardRadius),
      min: k.min,
      max: k.max,
      description: k.label ?? k.propertyName,
      provenance: k.provenance
    )
  }
}

@SerenaScene(name: "settings", description: "Interactive settings dashboard")
enum SettingsScene {}
```

## Live development loop with `serena dev`

Run `swift package --allow-writing-to-package-directory serena dev` (or `serena dev`) to start `DevRunner` with:

- File watching over `Sources` (customizable with repeatable `--watch <path>` and `--poll-ms <ms>`, clamped to `50...5000` ms, default `250` ms).
- Sub-50 ms live theme token patching via `--tokens <path>` (`TokenPatchLoader` / `--hot-tokens`), alongside staged `@c` shared-library view reloading (`DynamicViewReloader`).
- An automatically bound Unix domain inspector socket (`--inspector-sock <path>`, defaulting to `/tmp/serena-dev-<pid>.sock`) exported through `SERENA_INSPECTOR_SOCK` so local scripts and MCP agents reconnect automatically across reloads.

## MCP stdio bridge with `serena mcp`

`serena mcp` runs `MCPServerBridge`, a pure-Swift Model Context Protocol (MCP) stdio bridge (`serena-mcp`) with an auto-reconnecting Unix domain socket transport (`ReconnectingMCPInspectorTransport`). Pass `--inspector-sock <path>` or set `SERENA_INSPECTOR_SOCK` to attach to any live Serena window or `serena dev` session.

| MCP tool | `SerenaInspector` RPC method | Purpose |
| --- | --- | --- |
| `serena_tree_dump` | `tree.dump` | Dump semantic, layout, and `#fileID:#line` provenance JSON |
| `serena_capture_png` | `capture.png` | Capture a base64-encoded RGBA8 PNG screenshot |
| `serena_action_invoke` | `action.invoke` | Invoke a semantic accessibility action by `key` or `nodeID` |
| `serena_input_dispatch` | `input.dispatch` | Dispatch synthetic `click`, `move`, `key`, or `scroll` events |
| `serena_knob_list` | `knob.list` | List registered `@SerenaKnob` entries, bounds, and provenance |
| `serena_knob_set` | `knob.set` | Mutate a live knob by `id` and invalidate subtrees |
| `serena_layout_explain` | `layout.explain` | Explain layout sizing and constraints for a `key` or `nodeID` |
| `serena_pick_pixel` | `pick.pixel` | Hit-test logical `(x, y)` coordinates in paint order |
| `serena_perf_metrics` | `perf.metrics` | Read 120-frame GPU/CPU p50/p95 timings and process RSS |

Configure `serena mcp` as a stdio MCP server in an agent client:

```json
{
  "mcpServers": {
    "serena": {
      "command": "serena",
      "args": ["mcp", "--inspector-sock", "/tmp/serena.sock"]
    }
  }
}
```
