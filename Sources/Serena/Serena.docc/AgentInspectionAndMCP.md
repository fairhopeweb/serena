# Agent inspection and MCP

Inspect, drive, profile, and visually verify Serena applications deterministically using the opt-in `SerenaTooling` and `SerenaInspector` products together with `serena dev`, the 23-tool `serena mcp` stdio server, `llms.txt`, and the installable coding-agent skill.

## Deterministic headless CLI verification

Add `.product(name: "SerenaTooling", package: "serena")` alongside `Serena` to launch applications with ``/SerenaTooling/ToolingApp`` or ``/SerenaTooling/SerenaAppRunner``. Every executable launched through ``/SerenaTooling/SerenaAppRunner`` accepts `CLIArgs` flags for repeatable capture, input replay, and scene discovery:

| Flag | Purpose |
| --- | --- |
| `--snap OUT.png` | Write a deterministic RGBA8 PNG screenshot |
| `--tree OUT.json` | Write the semantic accessibility tree with layout bounds and `#fileID:#line` provenance |
| `--script FILE.json` | Replay timestamped synthetic input events on ``VirtualClock`` (``/SerenaTooling/ScriptReplay``) |
| `--trace OUT.jsonl` | Export a motion-lint JSONL trace |
| `--strip OUT.png` | Compose a tiled contact-sheet PNG across `--frames` and `--cols` (``/SerenaTooling/ContactStripComposer``) |
| `--video OUT.mp4` | Encode raw RGBA8 frames to `.mp4`, `.mov`, or `.webm` via `ffmpeg` (`Subprocess` 1.0) |
| `--at SECONDS` | Advance ``VirtualClock`` to `SECONDS` before capture |
| `--settle` | Advance frames until springs, animations, and commits settle |
| `--size WxH`, `--scale N` | Configure logical viewport size (default `800x600`) and backing scale (default `1.0`) |
| `--theme light\|dark`, `--fps N` | Select semantic color scheme and capture frame rate (default `60`) |
| `--scene NAME`, `--list-scenes` | Select a registered scene or print registered scenes as JSON |
| `--hot-tokens PATH` | Apply and live-watch JSON theme token overrides (``/SerenaTooling/TokenPatchLoader``) |
| `--window`, `--headless` | Force interactive window mode or deterministic headless mode |
| `--inspector-sock PATH` | Serve the live `SerenaInspector` JSON-RPC server on Unix domain socket `PATH` |
| `--inspector-tcp HOST:PORT` | Serve the live `SerenaInspector` JSON-RPC server on a loopback TCP endpoint (`127.0.0.1`, `localhost`, or `::1`) |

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

## Live SerenaInspector JSON-RPC server

`SerenaInspector` embeds a `SwiftNIO` (`NIOPosix`) + `ServiceLifecycle` newline-framed JSON-RPC 2.0 server (`InspectorServer`) bound to a Unix domain socket (`--inspector-sock <path>`) or loopback TCP (`--inspector-tcp 127.0.0.1:PORT`, useful on Windows or containers where Unix domain sockets are less convenient). Combine `--window` with either transport to inspect and drive an interactive desktop window live:

```bash
swift run serena-showcase --window --inspector-sock .serena/dev.sock
swift run serena-showcase --window --inspector-tcp 127.0.0.1:47890
```

`AppHostInspectorAdapter` exposes 21 live JSON-RPC methods (`inspector.ping`, `tree.dump`, `capture.png`, `layout.overlay`, `capture.strip`, `pixel.diff`, `a11y.audit`, `layout.explain`, `pick.pixel`, `action.invoke`, `input.dispatch`, `knob.list`, `knob.set`, `tokens.patch`, `theme.set`, `window.resize`, `scene.list`, `scene.switch`, `motion.inspect`, `trace.export`, and `perf.metrics`).

Example request and response over the inspector socket:

```json
{"jsonrpc":"2.0","id":1,"method":"layout.explain","params":{"key":"increment-button"}}
```

```json
{"jsonrpc":"2.0","id":1,"result":{"nodeID":"42","layoutNodeID":4,"display":"flex","availableWidth":800,"availableHeight":600,"intrinsicSize":{"width":118,"height":36},"clampedByMinMax":false,"flexDelta":0,"finalRect":{"x":341,"y":282,"width":118,"height":36},"reason":"flex item sized from intrinsic content"}}
```

## Registering scenes and live knobs

Expose named scenes and live-tunable parameters directly to ``/SerenaTooling/SerenaAppRunner`` and `SerenaInspector` using plain Swift values and ``SourceProvenance``:

- **`InspectorKnobStore`**: Registers typed float, boolean, and string knobs (`registerFloat`, `registerBool`, `registerString`) with bounds and call-site ``SourceProvenance`` for live mutation via `knob.list`, `knob.set`, and `KnobsHUDOverlay`.
- **``/SerenaTooling/AppSceneEntry`` and ``/SerenaTooling/SceneRegistry``**: Registers named scenes and descriptions with ``/SerenaTooling/SerenaAppRunner`` for `--scene`, `--list-scenes`, `scene.list`, and `scene.switch`.

```swift
import Serena
import SerenaInspector
import SerenaTooling

struct PanelKnobs: Sendable {
  static let cardRadiusID = "panel.radius"
  var cardRadius: Float = 12

  func register(into store: InspectorKnobStore) {
    store.registerFloat(
      id: Self.cardRadiusID,
      value: Double(cardRadius),
      min: 4,
      max: 28,
      description: "Card Radius",
      provenance: SourceProvenance()
    )
  }
}

let scenes = [
  AppSceneEntry(name: "settings", description: "Interactive settings dashboard") {
    SettingsView()
  }
]
```

## Live development loop with serena dev

Invoke the development runner via `serena dev` (preinstalled CLI), `swift run serena-cli dev` (inside the Serena checkout), or `swift package --allow-writing-to-package-directory serena dev` (inside a downstream package):

- **Sub-50 ms OS file watching (``/SerenaTooling/NativeFileWatcher``)**: ``/SerenaTooling/DevRunner`` watches `Sources/` (plus repeatable `--watch <path>` directories) with kernel filesystem notifications (`kqueue` on Darwin, `inotify` on Linux, `FindFirstChangeNotificationW` on Windows, with automatic polling fallback via `--poll-ms`). On `.swift` edits, ``/SerenaTooling/DevRunner`` performs an incremental `swift build` and gracefully restarts the child process.
- **In-place live token patching (``/SerenaTooling/TokenPatchLoader``)**: Edits to `--tokens tokens.json` apply directly inside the running app via `--hot-tokens` with zero rebuild or restart.
- **Explicit C-ABI library reloading (``/SerenaTooling/DynamicViewReloader``)**: ``/SerenaTooling/DynamicViewReloader`` is an opt-in `@safe` `dlopen`/`dlsym`/`dlclose` loader for Swift `@c`-exported shared libraries that require explicit staged reloads; standard Swift `View.body` edits in `serena dev` rebuild and restart the child executable rather than hot-swapping Swift bodies automatically.
- **Workspace-local socket and `.serena/dev-session.json` auto-discovery**: ``/SerenaTooling/DevRunner`` binds `<package-path>/.serena/dev.sock` by default (falling back to a short `/tmp/` hash path only when the Unix socket path exceeds 100 bytes), passes `SERENA_INSPECTOR_SOCK` and `--inspector-sock` (plus optional `--inspector-tcp`) to the child app process, and writes `<package-path>/.serena/dev-session.json` and `.serena/dev.log`. External MCP clients discover the active session from `.serena/dev-session.json` automatically without exporting shell variables.

## MCP stdio server with serena mcp

`serena mcp` (or `swift run serena-cli mcp`) runs ``/SerenaTooling/MCPServerBridge``, a pure-Swift Model Context Protocol stdio server with bounded backoff reconnection across `serena dev` rebuilds. When invoked with no flags inside a workspace running `serena dev`, it auto-discovers `.serena/dev-session.json`. You can also pass `--inspector-sock <path>`, `--tcp <host:port>`, or set `SERENA_INSPECTOR_SOCK` / `SERENA_INSPECTOR_TCP`.

Every visual capture tool returns native MCP `type: "image"` (`mimeType: "image/png"`) content blocks alongside structured metadata so multimodal coding agents inspect rendered screenshots directly. All 23 tools include MCP tool annotations (`readOnlyHint`, `idempotentHint`, `destructiveHint`, `openWorldHint`):

| MCP tool | Transport / RPC | Annotations | Purpose |
| --- | --- | --- | --- |
| `serena_ping` | `inspector.ping` | Read-only | Check connectivity, viewport size, scale, `frameCount`, and `needsCommit` |
| `serena_tree_dump` | `tree.dump` | Read-only | Export semantic, layout, and `#fileID:#line` provenance JSON |
| `serena_capture_png` | `capture.png` | Read-only | Capture live framebuffer as native MCP `type: "image"` PNG |
| `serena_layout_overlay` | `layout.overlay` | Read-only | Capture PNG annotated with bounding boxes and `.id(...)` labels |
| `serena_capture_strip` | `capture.strip` | Read-only | Capture multi-frame animation contact sheet as MCP `type: "image"` PNG |
| `serena_pixel_diff` | `pixel.diff` | Read-only | Diff framebuffer against a baseline PNG via ``/SerenaTooling/PixelDiff`` + diff image |
| `serena_a11y_audit` | `a11y.audit` | Read-only | Lint unlabeled controls, duplicate `.id(...)`, `< 24 px` targets, and focus issues |
| `serena_layout_explain` | `layout.explain` | Read-only | Explain Flexbox/Grid sizing, intrinsic size, clamps, and final rect |
| `serena_pick_pixel` | `pick.pixel` | Read-only | Paint-order hit test at logical `(x, y)` with provenance |
| `serena_motion_inspect` | `motion.inspect` | Read-only | Inspect active animations, mounted/exiting nodes, and hitch status |
| `serena_trace_export` | `trace.export` | Read-only | Export motion-lint JSONL trace and `frameCount` |
| `serena_perf_metrics` | `perf.metrics` | Read-only | Read 120-frame p50/p95 CPU/GPU timings, backend info, and RSS |
| `serena_knob_list` | `knob.list` | Read-only | List registered `InspectorKnobStore` entries, bounds, and provenance |
| `serena_scene_list` | `scene.list` | Read-only | List declared ``Window`` and `NamedScene` descriptors |
| `serena_dev_status` | Local `.serena/dev-session.json` | Read-only | Read `serena dev` build/reload state, active product, and socket path |
| `serena_dev_logs` | Local `.serena/dev.log` | Read-only | Read recent `serena dev` build and app stdout/stderr logs |
| `serena_knob_set` | `knob.set` | Idempotent write | Mutate a live knob by `id` and optionally commit |
| `serena_tokens_patch` | `tokens.patch` | Idempotent write | Apply a live JSON token override (`palette`, `radii`, `spacing`, `colorScheme`) |
| `serena_theme_set` | `theme.set` | Idempotent write | Switch active color scheme (`light` or `dark`) |
| `serena_window_resize` | `window.resize` | Idempotent write | Resize viewport to logical `(width, height)` |
| `serena_scene_switch` | `scene.switch` | Idempotent write | Switch the live inspector host to a named scene |
| `serena_action_invoke` | `action.invoke` | Mutating | Invoke a semantic action (`press`, `focus`, `setValue`, `select`, etc.) by key or `nodeID` |
| `serena_input_dispatch` | `input.dispatch` | Mutating | Dispatch synthetic pointer (`click`, `move`), `key`, or `scroll` events |

### MCP resources, prompts, llms.txt, and coding-agent skill

- **MCP `resources/*`**: Exposes live resources (`serena://tree`, `serena://tokens`, `serena://dev/session`, and `serena://docs/llms`) via `resources/list` and `resources/read`.
- **MCP `prompts/*`**: Exposes guided workflow templates (`visual-qa-review`, `a11y-audit-fix`, and `motion-hitch-check`) via `prompts/list` and `prompts/get`.
- **Agent discovery files**: Repository root `llms.txt` (compact index) and `llms-full.txt` (self-contained reference) are published alongside `/docs` on static hosting, and `.agents/skills/serena/SKILL.md` provides an installable coding-agent skill covering Serena's SwiftUI deltas and visual QA loop.

Zero-config `.mcp.json` generated automatically by `serena init`:

```json
{
  "mcpServers": {
    "serena": {
      "command": "serena",
      "args": ["mcp"]
    }
  }
}
```

When running from a Serena repository checkout without a global `serena` binary on `PATH`, set `"command": "swift"` and `"args": ["run", "serena-cli", "mcp"]`.

See <doc:TestingAndVerification> for automated ``/SerenaTooling/HeadlessSession`` testing patterns.
