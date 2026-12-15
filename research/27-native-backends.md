# Doc 27 · Native event loop decision and qualification record

Serena selects the event loop at build time. A live app can call an unrelated
`@MainActor` SDK with ordinary Swift concurrency. The SDK can suspend, wait for background
work and resume on the initial thread throughout launch, window activity and teardown.

| Host | Wait and dispatch | Ownership |
| --- | --- | --- |
| macOS | Cocoa SDL and windowless AppKit | Invoke a nonblocking AppKit turn even with pending Serena commands. Reject entry from a running main loop. |
| Linux | Swift Foundation default mode and Dispatch sources | SDL drains X11 input. The read source observes readiness and borrows the display until cancellation completes. |
| Windows x64 | Swift 6.4.3 Dispatch event and `MsgWaitForMultipleObjectsEx` | SDL removes messages while a Windows host is pumping. A bounded Unicode message pump serves the windowless phase. |

## Windows backend decision

The [Windows x64 runtime probe](https://github.com/vercel-labs/serena)
found `PeekMessageA` and `DispatchMessageA` in the installed Swift 6.4.3 Foundation DLL.
[Foundation registers all input](https://github.com/swiftlang/swift-corelibs-foundation/blob/swift-6.4.3-RELEASE/Sources/Foundation/RunLoop.swift#L87-L95)
on its default mode. [CoreFoundation removes a message](https://github.com/swiftlang/swift-corelibs-foundation/blob/swift-6.4.3-RELEASE/Sources/CoreFoundation/CFRunLoop.c#L3140-L3157)
before returning to its caller. This bypasses the [SDL hook, mouse-warp check and message tick](https://github.com/libsdl-org/SDL/blob/release-3.4.22/src/video/windows/SDL_windowsevents.c#L2626-L2652).
That ordering rules out Path 1 for Windows. The import table alone cannot establish the
behavior of a particular IME.

Use Phase 72 Path 2 on Windows only. The [Windows C leaf](../Sources/CSerenaWindowsMainLoop/SerenaWindowsMainLoop.c)
checks the loaded DLL and resolves two private exports. The
[Swift 6.4.3 implementation](https://github.com/swiftlang/swift-corelibs-libdispatch/blob/2017c8a7ed86a201604cec55cd648b725afadab5/src/queue.c#L7056-L7083)
returns a borrowed auto-reset event. Every successful event wait owes exactly one dispatch
callback. Never close or reset this handle. A nonblocking job turn only checks the event.
The combined wait also observes queued Win32 input, including previously inspected input.
It leaves message removal to the native event phase. A thread-local message observer
records a removed `WM_QUIT` for the desktop controller without modifying the message.
The CRT initializer records the entry thread before the first Swift launch attempt.

The hosted experiment observed both exports, a main-queue callback, a delayed main-actor
resumption and an independent thread message on the original thread. This is an engineering
recommendation for the release candidate. **Explicit architecture approval of this private
ABI remains a release requirement.** There is no runtime fallback when validation fails.

### Runtime upgrade procedure

1. Inspect the new release's queue source, event lifetime, calling convention, callback
   reentrancy and thread affinity. Confirm the exports from an official x64 installation.
2. Verify the installed `dispatch.dll` SHA-256. The qualified Swift 6.4.3 x64 value is
   `4d530b5de15c80696e3ea94c8358c669ab71090f26da313695f9e6567e8cedd9`.
   Update the C leaf, [packager](../Sources/SerenaCLIKit/Distribution/WindowsRuntimeImage.swift),
   tests and [Windows workflow](../.github/workflows/windows.yml) in the same review.
3. Run the lifecycle tests, then execute the packaged probe with only system directories
   on PATH. Verify that a changed digest, architecture, SDK or missing DLL fails staging.
   Retain the installation and runtime evidence alongside the candidate revision.
4. Requalify visible input, IME composition, mouse capture, modal operations, accessibility
   and WebView2 on an interactive desktop. A message-only HWND covers posted messages only.

## Linux ownership and packaging

Path 1 keeps private Dispatch symbols out of Linux apps. Full Foundation has a real
[Linux distribution cost](27-linux-runloop-probe.md). The packager checks the desktop and
main-loop symbols, exact importer edges and matching Swift runtime directories before
staging. Keep build evidence intact until the packager processes the executable.

The display lease starts before source extraction and remains active between waits.
After the last reference is released, the dispatcher must acknowledge cancellation before
the host destroys its display. An unrecoverable main executor or cancellation failure
terminates with a platform diagnostic. Returning normally could strand a suspended SDK
call or let a later session reuse a descriptor still observed by the runtime.

During native launch Serena installs handlers for default SIGTERM and SIGINT dispositions.
An async-signal-safe write wakes a Dispatch source on the main queue. The controller then
performs ordinary cooperative shutdown. Existing handlers and inherited ignores remain in
place. One close-on-exec eventfd lives for the process lifetime so a delayed handler cannot
write to a reused descriptor. A generation check rejects stale callbacks.

## Local qualification, 2026-12-15

- macOS 27 arm64, Swift 6.4.3. A producer chained 10,000 bridge callbacks. The queued
  main actor job ran after the first callback. Nested and task-based launches failed
  before the app factory ran. Delayed delegates from the first launch could not submit
  to the second through either a background queue or the main queue. During menu tracking,
  AppKit and nested run loop callbacks observed no session. The selected action retained
  its app session. Both an explicit incompatible driver and a dummy driver discovered
  through a custom factory failed admission. Hidden Cocoa windows passed the metadata,
  phase and persistent storage checks.
- Linux arm64, Swift 6.4.3. Dummy and X11 under Xvfb each opened two windows, recorded
  nine lifecycle events and completed a second launch. Both drivers shut down cooperatively
  on SIGINT and SIGTERM. The extracted debug tarball ran with `LD_LIBRARY_PATH` unset
  through `AppRun` and completed both launches on the dummy driver.
- Linux idle sample. Two hidden windows in separate processes, one per driver, settled
  for two seconds with no app deadline. Over the next 60 seconds both owner threads
  used zero CPU ticks. The dummy process used one tick and the X11 process used zero
  at 100 ticks per second. These are single container samples with a 10 ms resolution.
  The process received SIGTERM after sampling.

## Regression checks

Run the following from the repository root with the pinned Swift toolchain.

```sh
export SERENA_LIFECYCLE_PROBE=1
swift build --product serena-lifecycle
probe="$(swift build --show-bin-path)/serena-lifecycle"
"$probe" --drivers
"$probe" --storage
"$probe"
```

Start with `SDL_VIDEO_DRIVER` and `SDL_VIDEODRIVER` unset for driver admission tests.
On a logged-in Mac, run `SERENA_MENU_SPIKE=1 "$probe"` to include native popup tracking
and responder actions. The macOS desktop loop requires Cocoa even for a hidden window.

On Linux, specify `SERENA_LIFECYCLE_VIDEO_DRIVER=dummy` or run under Xvfb with
`SERENA_LIFECYCLE_VIDEO_DRIVER=x11`. Use an external timeout for the timer-free idle check.

```sh
timeout 30 bash scripts/check-main-loop-signals.sh "$probe"
SERENA_LIFECYCLE_VIDEO_DRIVER=x11 timeout 30 xvfb-run -a bash scripts/check-main-loop-signals.sh "$probe"
```

On Windows use `serena-lifecycle.exe --idle-stop` under the workflow's process timeout.
This checks main-job turn isolation, a Unicode character, thread posts, and idle quit.
The ordinary launch tests an unrelated SDK, cancellation, busy windowless service, external
delegates, consecutive launches and the last suspended operation during shutdown.
Callbacks from other task trees must use a session captured at registration. A foreign
callback cannot discover a new destination just because it arrives on the main thread.

The [qualification protocol](27-qualification.md) defines the complete release matrix.
An arm64 container, dummy video, Xvfb or a hosted Windows desktop by itself cannot qualify
interactive x86_64 X11, XWayland, Cocoa, input methods or real device timing.
