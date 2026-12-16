# macOS titlebar layout

On macOS 27, a hidden titlebar with a sidebar material can finish laying out
the system buttons after its window becomes key. A resize or another key
transition need never occur. The window-scoped `NSWindow.didUpdateNotification`
is delivered after that layout pass. `MacTrafficLights` checks the requested
insets then, keeping AppKit's horizontal spacing and skipping frame writes
when the controls are already in place. Fullscreen uses the system layout.

## Verification

Run `swift test --filter OverlayPanelSpikeTests` on macOS. The isolated
`titlebarLayoutDuringPresentation` test moves the buttons away from the
requested positions and calls `NSWindow.update()` on a hidden window. It checks
the close button's top and leading insets, zoom button spacing, stability
across consecutive updates and observer removal on invalidation.
With a logged-in display, set `SERENA_OVERLAY_SPIKE=1` for the SDL checks.

To check presentation on a Mac, launch a window with `.windowStyle(.hiddenTitleBar)`,
`.windowToolbarStyle(.unified)`, `.windowTrafficLightOffset([16, 19])` and
`.behindWindowMaterial(.sidebar)`. Inspect the system close button in window
coordinates before switching applications. In a launch trace on macOS 27.2.1,
AppKit reduced the titlebar container from 52 to 32 points and placed the
14-point close button at a 9-point inset on both axes. The next window update
restored the 52-point container. Six samples of the foreground window's
close button over the first second all measured 16 points from the left
and 19 points from the top.
