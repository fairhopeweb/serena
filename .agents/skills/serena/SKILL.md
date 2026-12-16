---
name: serena
description: Build, style, test, visually verify, and package native cross-platform Swift 6.4.4+ desktop applications with the Serena GPU UI framework, HeadlessSession, and Serena MCP v2 tools.
---

# Serena Coding-Agent Skill

Use this skill whenever creating, modifying, debugging, visually auditing, testing, or packaging a **Serena** Swift 6.4.4+ desktop UI application (`import Serena`, `ToolingApp`, `HeadlessSession`, `serena init`, `serena dev`, `serena mcp`, `serena package`, or `serena.json`).

The [DocC catalog](../../../Sources/Serena/Serena.docc/Serena.md) is the authoritative guide to
products and workflows. `import Serena` re-exports only `SerenaCore`, `SerenaUI`, and
`SerenaDesktop`. Add optional products to the targets that use them and import them explicitly.

## Mandatory Invariants

1. **Portable app code:** Never import `AppKit`, `UIKit`, `CoreGraphics`, `CoreText`, `CoreAnimation`, `QuartzCore`, `Combine`, `SwiftUI`, `ObjectiveC`, or bare unguarded `Foundation` in portable app code. The framework isolates Apple integration in guarded leaf targets. Keep Dispatch inside audited infrastructure boundaries, not in app views or models.
2. **Guarded `FoundationEssentials`:** When foundation APIs are needed, guard them:
   ```swift
   #if canImport(FoundationEssentials)
     internal import FoundationEssentials
   #else
     internal import Foundation
   #endif
   ```
3. **UI isolation.** Use `@AppActor` (aliased `@UIActor`) for view state, view helper methods and `HeadlessSession` tests. Keep SDKs and their stores on `@MainActor` and pass sendable snapshots and actions across the boundary. `@RenderActor` runs animations, `Live<T>` sampling, and GPU submission on a dedicated OS thread.
4. **Stable `.id(...)` and accessibility hooks:** Put `.id("kebab-case-id")` and `.accessibilityLabel(...)` on every interactive control (`Button`, `Toggle`, `Slider`, `Picker`, `TextField`, selectable rows) and root container. MCP `serena_action_invoke`, `serena_layout_explain`, `serena_a11y_audit`, and `HeadlessSession.press(id:)` rely on these hooks.
5. **Choose `ToolingApp` vs. slim `App` intentionally:**
   - **`ToolingApp`** (`Serena` + `SerenaAppTooling`): Default for active development and agent workflows — unlocks `--snap`, `--tree`, `--script`, `--trace`, `--strip`, `--inspector-sock`, `--hot-tokens`, `--scene`, `--list-scenes`, and `serena dev`.
   - **Slim `App`** (`Serena` only via `serena init --slim`): Keeps capture and inspection out of the executable. Add `SerenaTesting` for `HeadlessSession` and `SerenaRender` for `PixelDiff` to the test target.
6. **Strict Swift 6.4.4+ hygiene:** Build with `.strictMemorySafety()` and `.treatAllWarnings(as: .error)`. Format and lint with `swift format lint --strict`. Write all tests with **Swift Testing** (`import Testing`, `@Suite`, `@Test`, `#expect`) — never `XCTest`.
7. **Verified symbols only:** Pass only canonical Lucide 1.89.0 names or SF Symbol aliases present in `SerenaStarterSymbolPack.shared` to `Image(systemName:)`, and pin pre-1.0 SwiftPM dependencies to `branch: "main"` (or `--serena-path` locally).

## Autonomous Build & Visual Verification Workflow

Follow this loop whenever creating or editing Serena UI:

1. **Scaffold or inspect the project:**
   - New app: run `serena init <Name> --template counter|workspace|settings|three-pane|spotlight-hud` (add `--slim` for a `Serena`-only executable target).
   - Existing app: inspect `Package.swift`, `serena.json`, `tokens.json`, `.mcp.json`, and `Tests/`.
2. **Verify with deterministic `HeadlessSession` unit tests first:**
   - Mount the root view in an `@AppActor` Swift Testing `@Test` with `HeadlessSession(width:height:theme:)`.
   - Call `try await session.settle()`, verify `snapPNG()` returns a valid PNG, interact via `press(id:)` / `type(_:)` / `setTheme(_:)`, assert real rendered changes with `PixelDiff.compare(before, after)`, and assert semantic IDs/labels in `treeJSON()`.
   - Run `swift test` (or `SERENA_REQUIRE_GPU=1 swift test` when hardware/Lavapipe GPU verification is required).
3. **Run the live dev + MCP v2 visual loop for `ToolingApp`:**
   - Start `serena dev` in the project root. It writes `.serena/dev-session.json` so `.mcp.json` (`serena mcp`) connects with zero manual socket flags and auto-reconnects across rebuilds.
   - Call `serena_ping` and `serena_dev_status` to confirm connection health.
   - Visually inspect rendered UI with `serena_capture_png` (returns a native MCP `type: "image"` PNG) and `serena_layout_overlay` (draws bounding boxes + `.id(...)` annotations).
   - Audit accessibility with `serena_a11y_audit` and resolve any missing labels, duplicate IDs, or `< 24 px` hit targets.
   - Drive interactive flows with `serena_action_invoke` and `serena_input_dispatch`; inspect motion with `serena_capture_strip` and `serena_motion_inspect`; check regressions with `serena_pixel_diff`; iterate styling live with `serena_tokens_patch`, `serena_theme_set`, and `serena_window_resize`.
4. **Lint, test, and package before finishing:**
   - `swift format lint --strict --recursive Sources Tests Package.swift`
   - `swift build` and `swift test`
   - `serena package --dry-run` (and `serena package` when producing distributable artifacts).

## Framework checkout

Run `swift run --package-path Examples serena-showcase --window` for a desktop example.
The benchmark (`swift run -c release serena-bench --check-alloc`) and macOS shader compiler
(`swift run serena-metallib`) use the root package.

## Reference Guides

- [SwiftUI Parity & Deltas](references/swiftui-deltas.md) — Exact differences between SwiftUI and Serena (`@AppActor`, `StylePatch` order barriers, zero-macro lazy `@State`, `@Environment(Model.self)`, `Live<T>`/`LiveBars`, `FontResolutionPolicy`, `AsyncImageLoader`, `ResourceBundleRef`, `OverlayPanel`/`MenuBarExtra`).
- [MCP Visual Verification & Shipping Loop](references/mcp-visual-loop.md) — Zero-config `.mcp.json`, `.serena/dev-session.json`, complete 23-tool MCP v2 reference, visual QA checklist, `serena.json` schema, and `serena package` shipping commands.
