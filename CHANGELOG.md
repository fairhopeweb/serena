# Changelog

## [Unreleased]

Serena is a pre-1.0 desktop framework for Swift 6.4.4 or later. APIs can change between
revisions. See [Getting started](Sources/Serena/Serena.docc/GettingStarted.md) for platform
requirements and instructions for running an app from a checkout.

### Added

- Declare windows, scenes, and controls with `App` and `View`. Use `@State`, `@Observable`,
  and `@Environment` to manage state on `@AppActor`.
- Build interfaces with stacks, grids, custom layouts, virtualized lists, and navigation.
  Draw paths, animate transitions, and update live values on a dedicated render thread.
- Render with Metal on macOS and WebGPU on Linux and Windows. Use bundled fonts, system
  font discovery, and vector symbols for text and icons.
- Add code views, Markdown, diagrams, localization, or embedded web content through
  [optional products](Sources/Serena/Serena.docc/Serena.md#specialized-libraries).
- Test interactions without a window using `SerenaTesting.HeadlessSession`. Capture PNGs,
  compare pixels, inspect the semantic tree, and advance animations with a virtual clock.
- Use `SerenaAppTooling` for named scenes, headless capture, and live inspection. Connect
  an [MCP client](Sources/Serena/Serena.docc/AgentInspectionAndMCP.md) to inspect layout,
  invoke actions, and check accessibility labels.
- Scaffold an app with `serena init`, run it with `serena dev`, and produce platform
  [distribution packages](docs/building-and-packaging.md) with `serena package`.

### Fixed

- Headless startup can await work on the main actor without blocking the main thread.
- Live token reloads reconcile edits made during watcher startup and keep the last valid
  theme when a save contains malformed JSON.
- The MCP stdio transport flushes pending responses on input EOF and supports cancellation
  with a stalled peer.
- Linux and Windows packaging checks verify the origin of Swift runtime dependencies.
