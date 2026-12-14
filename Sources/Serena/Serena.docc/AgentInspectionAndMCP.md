# Agent inspection and MCP

Inspect, drive, profile, and visually verify Serena applications deterministically using the opt-in `SerenaAppTooling`, `SerenaTesting`, and `SerenaInspector` products together with `serena dev`, the 23-tool `serena mcp` stdio server, `llms.txt`, and the installable coding-agent skill.

## Deterministic headless CLI verification

Add `.product(name: "SerenaAppTooling", package: "serena")` alongside `Serena` to launch applications with ``/SerenaAppTooling/ToolingApp`` or ``/SerenaAppTooling/SerenaAppRunner``. Every executable launched through ``/SerenaAppTooling/SerenaAppRunner`` accepts `CLIArgs` flags for repeatable capture, input replay, and scene discovery:

| Flag | Purpose |
| --- | --- |
| `--snap OUT.png` | Write a deterministic RGBA8 PNG screenshot |
| `--tree OUT.json` | Write the semantic accessibility tree with layout bounds and `#fileID:#line` provenance |
| `--script FILE.json` | Replay timestamped synthetic input events on ``VirtualClock`` (``/SerenaTesting/ScriptReplay``) |
| `--capture-fixture OUT.json` | Save a public `--scene`, capture settings, and a restricted synthetic `--script` for headless replay |
| `--replay-fixture FILE.json` | Run a trusted fixture in this executable. Request output files separately. |
| `--trace OUT.jsonl` | Export a motion-lint JSONL trace |
| `--strip OUT.png` | Save a PNG contact sheet with `--frames` frames arranged in `--cols` columns |
| `--video OUT.mp4` | Encode raw RGBA8 frames to `.mp4`, `.mov`, or `.webm` with `VideoRecorder` and `ffmpeg` |
| `--at SECONDS` | Advance ``VirtualClock`` to `SECONDS` before capture |
| `--settle` | Advance frames until springs, animations, and commits settle |
| `--size WxH`, `--scale N` | Configure logical viewport size (default `800x600`) and backing scale (default `1.0`) |
| `--theme light\|dark`, `--fps N` | Select semantic color scheme and capture frame rate (default `60`) |
| `--scene NAME`, `--list-scenes` | Select a registered scene or print registered scenes as JSON |
| `--hot-tokens PATH` | Apply and live-watch JSON theme token overrides (``/SerenaAppTooling/TokenPatchLoader``) |
| `--window`, `--headless` | Select a live window or headless capture in a `ToolingApp` executable. In process, use synchronous `SerenaAppRunner.launch` for live windows and async `SerenaAppRunner.run` for headless work. |
| `--inspector-sock PATH` | Serve the live `SerenaInspector` JSON-RPC server on Unix domain socket `PATH` |
| `--inspector-tcp HOST:PORT` | Serve the live `SerenaInspector` JSON-RPC server on a loopback TCP endpoint (`127.0.0.1`, `localhost`, or `::1`) |

From the repository root, capture a settled screenshot and tree:

```bash
swift run --package-path Examples serena-showcase \
  --scene primitives \
  --snap /tmp/primitives.png \
  --tree /tmp/primitives.json \
  --settle
```

For apps that expose `search-input` and `increment-button`, save the following example as `flow.json` and pass `--script flow.json`. The flag accepts a JSON array (or `{"events": [...]}`) of timestamped events supporting `click`, `move`, `press`, `focus`, `type`, `key`, `scroll`, `resize`, `theme`, and `settle`:

```json
[
  { "at": 0.0, "action": "focus", "id": "search-input" },
  { "at": 0.05, "action": "type", "text": "Metal" },
  { "at": 0.1, "action": "press", "id": "increment-button" },
  { "at": 0.2, "action": "settle" }
]
```

For a shareable test case, see <doc:TestingAndVerification>. Fixtures accept only pointer,
scroll, resize, theme, and settle events. Use `--script` alone for the example above.

## Live SerenaInspector JSON-RPC server

`SerenaInspector` embeds a `SwiftNIO` (`NIOPosix`) + `ServiceLifecycle` newline-framed JSON-RPC 2.0 server (`InspectorServer`) bound to a Unix domain socket (`--inspector-sock <path>`) or loopback TCP (`--inspector-tcp 127.0.0.1:PORT`, useful on Windows or containers where Unix domain sockets are less convenient). Combine `--window` with either transport to inspect and drive an interactive desktop window live:

```bash
swift run --package-path Examples serena-showcase --window --inspector-sock /tmp/serena-showcase.sock
swift run --package-path Examples serena-showcase --window --inspector-tcp 127.0.0.1:47890
```

`AppHostInspectorAdapter` exposes 21 live JSON-RPC methods (`inspector.ping`, `tree.dump`, `capture.png`, `layout.overlay`, `capture.strip`, `pixel.diff`, `a11y.audit`, `layout.explain`, `pick.pixel`, `action.invoke`, `input.dispatch`, `knob.list`, `knob.set`, `tokens.patch`, `theme.set`, `window.resize`, `scene.list`, `scene.switch`, `motion.inspect`, `trace.export`, and `perf.metrics`).

Example request and response over the inspector socket:

```json
{"jsonrpc":"2.0","id":1,"method":"layout.explain","params":{"key":"increment-button"}}
```

```json
{"jsonrpc":"2.0","id":1,"result":{"nodeID":"42","layoutNodeID":4,"display":"flex","availableWidth":800,"availableHeight":600,"intrinsicSize":{"width":118,"height":36},"clampedByMinMax":false,"flexDelta":0,"finalRect":{"x":341,"y":282,"width":118,"height":36},"reason":"flex item sized from intrinsic content"}}
```

### Check the tree revision before invoking an action

An app can commit a different action handler even if the screen looks unchanged. The revision
identifies a commit in one window. Reconnecting to the same window doesn't change it, but a
recreated window has a different revision even if it reuses a node ID. To check the revision
before acting, use `tree.dump` and `action.invoke` together:

1. Call `tree.dump` (`serena_tree_dump` in MCP). Check `windowID` and find the target by
   `key` or node `id`. Keep node IDs as strings. If `needsCommit` is `true`, wait for the
   update and fetch the tree again.
2. Pass the opaque `semanticRevision` string from that result as `expectedRevision` to
   `action.invoke` (`serena_action_invoke`). For the counter app in <doc:GettingStarted>,
   replace `REVISION_FROM_TREE` with that string:

   ```json
   {
     "key": "increment-button",
     "action": "press",
     "expectedRevision": "REVISION_FROM_TREE"
   }
   ```

3. Check `invoked` and fetch a fresh tree to verify the result. For an MCP tool result with
   `isError: true`, check the error code before deciding whether to retry:

   - `-32001`: The inspector rejected the action before dispatch. Check `data.reason` for
     `staleRevision`, `pendingChanges`, or `windowClosed`. Wait for pending changes to settle
     or reconnect if the window closed. Fetch the tree again and verify the window, target,
     and revision before retrying.
   - `-32002`: The MCP bridge can't confirm delivery. The action may have run even if the
     revision hasn't changed. Don't replay it. Inspect the tree and verify the effect before
     deciding whether another action is needed.

Omitting `expectedRevision` skips the revision and pending-change checks. A closing window
still rejects semantic actions. `input.dispatch` doesn't check revisions. Use the live tree,
not the headless `--tree` export.

## Capturing a live window

A directly presented frame need not have a CPU copy. A capture requests the rendered pixels
on demand; it doesn't advance the animation clock to reconstruct that frame. By default,
`capture.png` flushes pending app changes first. Pass `flush: false` to inspect the rendered
frame without committing edits. A resource change, a closed surface, or a resize can make an
exact capture unavailable. Wait for a complete presentation at the new size before retrying
rather than treating a failed capture as a transparent image. Keep the window size stable
throughout a strip capture.

## Registering scenes and live knobs

Expose named scenes and live-tunable parameters directly to ``/SerenaAppTooling/SerenaAppRunner`` and `SerenaInspector` using plain Swift values and ``SourceProvenance``:

- **`InspectorKnobStore`**: Registers typed float, boolean, and string knobs (`registerFloat`, `registerBool`, `registerString`) with bounds and call-site ``SourceProvenance`` for live mutation via `knob.list` and `knob.set`.
- **``/SerenaAppTooling/AppSceneEntry`` and ``/SerenaAppTooling/SceneRegistry``**: Registers named scenes and descriptions with ``/SerenaAppTooling/SerenaAppRunner`` for `--scene`, `--list-scenes`, `scene.list`, and `scene.switch`.

For declarative ``/SerenaAppTooling/ToolingApp`` types, the runnable catalog exposed by
`--list-scenes`, `--scene`, `scene.list`, and `scene.switch` includes parameterless `Window` and
`WindowGroup` declarations plus `NamedScene` entries, always skipping payload-only
`WindowGroup(..., for:)` groups. A `NamedScene` preview is an independent factory with synthetic
data and does not exercise `openWindow` or the typed group. Only live full-catalog launches
(without `--scene`) use those groups for `openWindow`; `--window --scene` runs a single scene.

```swift
import Serena
import SerenaInspector
import SerenaAppTooling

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

For the counter app in <doc:GettingStarted>, run
`swift run serena-cli dev --package-path ../HelloSerena` from the Serena checkout root.
From the app directory, use `swift package --allow-writing-to-package-directory serena dev`
or `serena dev` if you have `serena` on `PATH`.

- **OS file watching (`NativeFileWatcher`)**: `DevRunner` watches `Sources/` (plus repeatable `--watch <path>` directories) with kernel filesystem notifications (`kqueue` on Darwin, `inotify` on Linux, `FindFirstChangeNotificationW` on Windows, with automatic polling fallback via `--poll-ms`). On `.swift` edits, `DevRunner` performs an incremental `swift build` and gracefully restarts the child process.
- **In-place live token patching (``/SerenaAppTooling/TokenPatchLoader``)**: Edits to `--tokens tokens.json` apply directly inside the running app via `--hot-tokens` with zero rebuild or restart.
- **Workspace-local socket and `.serena/dev-session.json` auto-discovery**: `DevRunner` configures `<package-path>/.serena/dev.sock` by default (falling back to a short `/tmp/` hash path only when the Unix socket path exceeds 100 bytes), passes `SERENA_INSPECTOR_SOCK` and `--inspector-sock` (plus optional `--inspector-tcp`) to the child app process, and writes `<package-path>/.serena/dev-session.json` and `.serena/dev.log`. External MCP clients discover the active session from `.serena/dev-session.json` automatically without exporting shell variables.

## MCP stdio server with serena mcp

`serena mcp` runs `MCPServerBridge`, a Model Context Protocol stdio server that reconnects
across `serena dev` rebuilds. Start it in the app directory to discover `.serena/dev-session.json`.
For a client running at the Serena checkout root, use
`swift run serena-cli mcp --workspace ../HelloSerena` to search the counter app's directory.
Pass `--inspector-sock <path>` or `--tcp <host:port>` for an explicit endpoint. If you don't
specify one and the server finds no session, it checks `SERENA_INSPECTOR_SOCK` and
`SERENA_INSPECTOR_TCP`.

Every visual capture tool returns native MCP `type: "image"` (`mimeType: "image/png"`) content blocks alongside structured metadata so multimodal coding agents inspect rendered screenshots directly. All 23 tools include MCP tool annotations (`readOnlyHint`, `idempotentHint`, `destructiveHint`, `openWorldHint`):

| MCP tool | Transport / RPC | Annotations | Purpose |
| --- | --- | --- | --- |
| `serena_ping` | `inspector.ping` | Read-only | Check connectivity, viewport size, scale, `frameCount`, and `needsCommit` |
| `serena_tree_dump` | `tree.dump` | Read-only | Export semantic, layout, and `#fileID:#line` provenance JSON |
| `serena_capture_png` | `capture.png` | Read-only | Capture live framebuffer as native MCP `type: "image"` PNG |
| `serena_layout_overlay` | `layout.overlay` | Read-only | Capture PNG annotated with bounding boxes and `.id(...)` labels |
| `serena_capture_strip` | `capture.strip` | Read-only | Capture multi-frame animation contact sheet as MCP `type: "image"` PNG |
| `serena_pixel_diff` | `pixel.diff` | Read-only | Diff framebuffer against a baseline PNG via `PixelDiff` + diff image |
| `serena_a11y_audit` | `a11y.audit` | Read-only | Lint unlabeled controls, duplicate `.id(...)`, `< 24 px` targets, and focus issues |
| `serena_layout_explain` | `layout.explain` | Read-only | Explain Flexbox/Grid sizing, intrinsic size, clamps, and final rect |
| `serena_pick_pixel` | `pick.pixel` | Read-only | Paint-order hit test at logical `(x, y)` with provenance |
| `serena_motion_inspect` | `motion.inspect` | Read-only | Inspect active animations, mounted/exiting nodes, and hitch status |
| `serena_trace_export` | `trace.export` | Read-only | Export motion-lint JSONL trace and `frameCount` |
| `serena_perf_metrics` | `perf.metrics` | Read-only | Read 120-frame p50/p95 CPU/GPU timings, backend info, and RSS |
| `serena_knob_list` | `knob.list` | Read-only | List registered `InspectorKnobStore` entries, bounds, and provenance |
| `serena_scene_list` | `scene.list` | Read-only | List runnable ``Window``, `WindowGroup`, and `NamedScene` descriptors (always skipping payload-only groups) |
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
- **Agent discovery files**: Repository root `llms.txt` (compact index) and `llms-full.txt` (self-contained reference) are included alongside `/docs` in the static site build, and `.agents/skills/serena/SKILL.md` provides an installable coding-agent skill covering Serena's SwiftUI deltas and visual QA loop.

The `.mcp.json` generated by `serena init` expects `serena` on `PATH`:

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

If the client launches the server in the Serena checkout root instead, set `"command": "swift"`
and `"args": ["run", "serena-cli", "mcp", "--workspace", "../HelloSerena"]` for the counter app.

See <doc:TestingAndVerification> for automated ``/SerenaTesting/HeadlessSession`` testing patterns.
