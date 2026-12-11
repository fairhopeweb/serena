# macOS window display-link proof

Run `swift test --filter MacDisplayLinkSpikeTests` in a logged-in macOS session.
`MacDisplayLinkSpikeTests.windowTrackingTicks` first runs an independent `NSScreen` clock in
normal run-loop mode. A runner without a live screen clock reports a **skipped** test, not
hardware evidence. Once the control ticks, missing window attachment or stalled callbacks fail.

The test shows a native panel, attaches `NSWindow.displayLink(target:selector:)` on Thread 0,
and requests start, stop and restart from a detached task. It requires three new callbacks
in `NSEventTrackingRunLoopMode`, then another three in that same mode while changing the panel
frame. It checks positive native timestamps, plausible refresh samples, and off-thread teardown.
This exercises the common mode used during menu tracking and resizing. It does not synthesize a
mouse drag or measure sustained frame rate. Snapshot stress tests using injected samples are
concurrency tests, not display evidence.

Local Swift 6.4.3 arm64 macOS run: the Swift Testing spike reported `No live NSScreen display
clock` and skipped. A separate visible-window diagnostic also saw zero callbacks in both the
normal and tracking modes. This run does **not** establish live cadence. Repeat the spike in
an active desktop session and require a non-skipped result with the two tick counts.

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
