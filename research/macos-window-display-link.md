# macOS window display-link proof

Run in an active, logged-in macOS desktop session:

```sh
swift test --scratch-path /tmp/serena-build-display -j 2 --filter MacDisplayLinkSpikeTests
```

Require a **non-skipped** `windowTrackingTicks` pass and the printed `NSWindow display link`
counts. Exit code 0 alone is insufficient. The test first starts a separate `NSScreen` clock
in default run-loop mode. If it cannot start or produces no tick within one second, Swift
Testing reports `No live NSScreen display clock` and skips the window check. This does not
diagnose the cause. Once the control ticks, missing window attachment or stalled callbacks fail.

The test shows a native panel, attaches `NSWindow.displayLink(target:selector:)` on Thread 0,
and requests start, stop and restart from a detached task. It requires three new callbacks
in `NSEventTrackingRunLoopMode`, then another three in that same mode while changing the panel
frame. It checks positive native timestamps, plausible refresh samples, and off-thread teardown.
This exercises the common mode used during menu tracking and resizing. It does not synthesize a
mouse drag or measure sustained frame rate. Snapshot stress tests using injected samples are
concurrency tests, not display evidence.

## Native observations

- 2026-12-12, checkout based on `0d295ad`, Swift 6.4.3, macOS 27.2.1 (26B131), Apple M5 Pro
  (arm64). AppKit reported a 2× built-in Retina display and a 2× LG UltraFine. The backend
  under test is AppKit’s per-window `CADisplayLink`, not a GPU presentation path.
- `swift test --skip-build --filter MacDisplayLinkSpikeTests` passed without skipping and
  printed `NSWindow display link: tracking=3, resizing=3`. The test stops each observation
  after at least three ticks. This result does not verify delivery on both screens, movement
  between them, or a particular refresh rate.
- A separate Swift 6.4.3 arm64 macOS run skipped with `No live NSScreen display clock`.
  A visible-window diagnostic in that session saw zero callbacks in normal and tracking modes.
  Neither observation counts as a pass.

## Production path

In production `DesktopWindowLoop.prepareSingleWindowSlot` binds a separate pacer to each live
Cocoa window, including dynamically opened windows. Only Thread 0 borrows `nativeWindowHandle`;
the display target keeps a weak window reference for screen changes. The main pump refreshes
policy and propagates changed maximum rates to the app actor. The scene environment write
tracker preserves explicit overrides, even those equal to a screen rate or the 60 Hz default.
An unavailable maximum falls back
to the reciprocal minimum refresh interval on the same screen, then 60 Hz. A missed callback
cannot block rendering: the worker uses the policy interval as its deadline, allowing a live
clock half a frame of callback jitter. Teardown
joins each window's workers and invalidates its link before closing the native host.

`DisplayLinkPacerTests` checks hardware-effect ordering, cancellation, missing callbacks and
per-frame wakeups without requiring macOS. `DesktopPacingAndTrayTests` checks the launcher’s
window-handle handoff and independent rates with a two-window mock.
